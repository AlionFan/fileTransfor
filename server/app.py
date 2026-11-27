"""Private, single-account file relay. Run behind an HTTPS reverse proxy."""
from __future__ import annotations

import asyncio
import contextlib
import hashlib
import hmac
import os
from pathlib import Path
import secrets
import sqlite3
import threading
import time
from contextlib import asynccontextmanager
from urllib.parse import quote, urlsplit

from fastapi import Depends, FastAPI, Header, HTTPException, Request
from fastapi.responses import StreamingResponse, FileResponse, JSONResponse
from pydantic import BaseModel, Field
from starlette.background import BackgroundTask
from fastapi.staticfiles import StaticFiles

TTL = 86400


class Login(BaseModel):
    username: str = Field(max_length=128)
    password: str = Field(max_length=1024)
    device: str = Field(min_length=1, max_length=128)


class UploadStart(BaseModel):
    name: str = Field(min_length=1, max_length=240)
    size: int = Field(ge=0)


class Clip(BaseModel):
    text: str = Field(max_length=100_000)
    device: str = Field(min_length=1, max_length=128)
    expected_version: int = Field(ge=0)


def create_app(data_dir: str | Path | None = None, username: str | None = None,
               password: str | None = None, *, clock=time.time,
               max_file_bytes: int | None = None, quota_bytes: int | None = None):
    root = Path(data_dir or os.environ.get('RELAY_DATA', './data'))
    root.mkdir(parents=True, exist_ok=True)
    blobs = root / 'blobs'
    blobs.mkdir(exist_ok=True)
    account = username or os.environ.get('RELAY_USERNAME', 'admin')
    secret = password or os.environ.get('RELAY_PASSWORD', '')
    if len(secret) < 8:
        raise RuntimeError('RELAY_PASSWORD must contain at least 8 characters')
    salt = secrets.token_bytes(16)
    digest = hashlib.scrypt(secret.encode(), salt=salt, n=16384, r=8, p=1)
    max_file = max_file_bytes or int(os.environ.get('RELAY_MAX_FILE_BYTES', 2 * 1024**3))
    quota = quota_bytes or int(os.environ.get('RELAY_QUOTA_BYTES', 10 * 1024**3))
    lock = threading.RLock()
    attempts: dict[str, list[float]] = {}
    active: set[str] = set()

    @contextlib.contextmanager
    def db():
        with lock, sqlite3.connect(root / 'relay.sqlite3', timeout=30) as conn:
            conn.row_factory = sqlite3.Row
            conn.execute('PRAGMA busy_timeout=30000')
            conn.execute('BEGIN IMMEDIATE')
            yield conn

    with db() as c:
        c.executescript('''
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS sessions(token TEXT PRIMARY KEY, device TEXT, expires REAL);
        CREATE TABLE IF NOT EXISTS files(id TEXT PRIMARY KEY, name TEXT, size INTEGER,
          sha256 TEXT, device TEXT, created REAL, expires REAL, ready INTEGER DEFAULT 0);
        CREATE TABLE IF NOT EXISTS clipboard(id INTEGER PRIMARY KEY CHECK(id=1),
          text TEXT, device TEXT, version INTEGER NOT NULL, expires REAL);
        INSERT OR IGNORE INTO clipboard VALUES(1,NULL,NULL,0,NULL);
        ''')

    def purge():
        now = clock()
        with db() as c:
            expired = c.execute('SELECT id FROM files WHERE expires<=?', (now,)).fetchall()
            for row in expired:
                if row['id'] in active:
                    continue
                for suffix in ('', '.part'):
                    (blobs / (row['id'] + suffix)).unlink(missing_ok=True)
                c.execute('DELETE FROM files WHERE id=?', (row['id'],))
            c.execute('DELETE FROM sessions WHERE expires<=?', (now,))
            c.execute('UPDATE clipboard SET text=NULL, device=NULL, expires=NULL, version=version+1 '
                      'WHERE expires<=?', (now,))
        # Recover interrupted uploads and unreferenced blobs after a process crash.
        with db() as c:
            known = {r['id'] for r in c.execute('SELECT id FROM files')}
            for path in blobs.iterdir():
                key = path.name.removesuffix('.part')
                if key not in known and key not in active:
                    path.unlink(missing_ok=True)

    async def cleaner():
        while True:
            await asyncio.to_thread(purge)
            await asyncio.sleep(30)

    @asynccontextmanager
    async def lifespan(app):
        # A single worker owns this storage directory.
        with db() as c:
            for r in c.execute('SELECT id FROM files WHERE ready=0').fetchall():
                (blobs / (r['id'] + '.part')).unlink(missing_ok=True)
                (blobs / r['id']).unlink(missing_ok=True)
            c.execute('DELETE FROM files WHERE ready=0')
        task = asyncio.create_task(cleaner())
        yield
        task.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await task

    app = FastAPI(title='FileRelay', lifespan=lifespan)

    @app.middleware('http')
    async def no_cache(request: Request, call_next):
        response = await call_next(request)
        response.headers['Cache-Control'] = 'no-store'
        response.headers['X-Content-Type-Options'] = 'nosniff'
        response.headers['Referrer-Policy'] = 'no-referrer'
        response.headers['Content-Security-Policy'] = (
            "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; "
            "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
        return response

    def check_web_request(request: Request):
        origin = request.headers.get('origin')
        if request.headers.get('x-relay-web') != '1':
            raise HTTPException(403, 'Missing web request header')
        if origin:
            parsed = urlsplit(origin)
            if parsed.netloc != request.headers.get('host') or parsed.scheme not in ('https', 'http'):
                raise HTTPException(403, 'Cross-origin request rejected')

    def auth(request: Request, authorization: str = Header(default='')):
        if authorization.startswith('Bearer '):
            token = authorization[7:]
        else:
            token = request.cookies.get('relay_session', '')
            if not token:
                raise HTTPException(401, 'Please sign in')
            if request.method not in ('GET', 'HEAD'):
                check_web_request(request)
        token_hash = hashlib.sha256(token.encode()).hexdigest()
        with db() as c:
            row = c.execute('SELECT * FROM sessions WHERE token=? AND expires>?',
                            (token_hash, clock())).fetchone()
        if row is None:
            raise HTTPException(401, 'Session expired')
        return dict(row)

    @app.get('/health')
    def health():
        return {'status': 'ok'}

    @app.post('/api/login')
    def login(body: Login, request: Request):
        ip = request.client.host if request.client else 'unknown'
        now = clock()
        with lock:
            for key in list(attempts):
                attempts[key] = [t for t in attempts[key] if t > now - 60]
                if not attempts[key]:
                    del attempts[key]
            times = attempts.setdefault(ip, [])
            if len(times) >= 5:
                raise HTTPException(429, 'Too many attempts; retry in one minute')
            times.append(now)
        candidate = hashlib.scrypt(body.password.encode(), salt=salt, n=16384, r=8, p=1)
        if not (hmac.compare_digest(body.username.encode(), account.encode()) and hmac.compare_digest(candidate, digest)):
            raise HTTPException(401, 'Invalid username or password')
        token = secrets.token_urlsafe(32)
        expires = now + 30 * TTL
        with db() as c:
            c.execute('INSERT INTO sessions VALUES(?,?,?)',
                      (hashlib.sha256(token.encode()).hexdigest(), body.device, expires))
        return {'token': token, 'expires_at': expires}

    @app.post('/api/web/login')
    def web_login(body: Login, request: Request):
        check_web_request(request)
        result = login(body, request)
        response = JSONResponse({'expires_at': result['expires_at']})
        response.set_cookie('relay_session', result['token'], max_age=30 * TTL,
                            httponly=True, samesite='strict', path='/api',
                            secure=request.url.hostname not in ('localhost', '127.0.0.1', '::1', 'testserver'))
        return response

    @app.post('/api/logout')
    def logout(session=Depends(auth)):
        with db() as c:
            c.execute('DELETE FROM sessions WHERE token=?', (session['token'],))
        response = JSONResponse({'ok': True})
        response.delete_cookie('relay_session', path='/api')
        return response

    @app.get('/api/sync')
    def sync(session=Depends(auth)):
        now = clock()
        with db() as c:
            files = [dict(r) for r in c.execute(
                'SELECT id,name,size,sha256,device,created,expires FROM files '
                'WHERE ready=1 AND expires>? ORDER BY created DESC', (now,))]
            clip = dict(c.execute('SELECT * FROM clipboard WHERE id=1').fetchone())
            if clip['expires'] is not None and clip['expires'] <= now:
                c.execute('UPDATE clipboard SET text=NULL,device=NULL,expires=NULL,version=version+1 WHERE id=1')
                clip = dict(c.execute('SELECT * FROM clipboard WHERE id=1').fetchone())
        return {'server_time': now, 'files': files, 'clipboard': clip,
                'max_file_bytes': max_file, 'quota_bytes': quota}

    @app.put('/api/files', status_code=201)
    async def upload(request: Request, name: str, session=Depends(auth)):
        name = name.replace('\\', '/').rsplit('/', 1)[-1].strip()
        if not name or len(name.encode()) > 240 or any(ord(ch) < 32 for ch in name) or name in ('.', '..'):
            raise HTTPException(400, 'Invalid filename')
        length_header = request.headers.get('content-length')
        try:
            reservation = int(length_header) if length_header is not None else max_file
        except ValueError:
            raise HTTPException(400, 'Invalid content length')
        if reservation < 0 or reservation > max_file:
            raise HTTPException(413, 'File exceeds size limit')
        key = secrets.token_hex(16)
        with db() as c:
            used = c.execute('SELECT COALESCE(SUM(size),0) FROM files').fetchone()[0]
            if used + reservation > quota:
                raise HTTPException(507, 'Server storage quota exceeded')
            active.add(key)
            c.execute('INSERT INTO files VALUES(?,?,?,?,?,?,?,0)',
                      (key, name, reservation, '', session['device'], clock(), clock() + TTL))
        size = 0
        sha = hashlib.sha256()
        part = blobs / (key + '.part')
        try:
            with part.open('wb') as out:
                async for chunk in request.stream():
                    size += len(chunk)
                    if size > reservation or size > max_file:
                        raise HTTPException(413, 'File exceeds declared size or limit')
                    sha.update(chunk)
                    await asyncio.to_thread(out.write, chunk)
            if length_header is not None and size != reservation:
                raise HTTPException(400, 'Incomplete upload')
            with db() as c:
                part.replace(blobs / key)
                now = clock()
                c.execute('UPDATE files SET size=?,sha256=?,created=?,expires=?,ready=1 WHERE id=?',
                          (size, sha.hexdigest(), now, now + TTL, key))
            return {'id': key, 'size': size, 'sha256': sha.hexdigest(), 'expires': now + TTL}
        except BaseException:
            part.unlink(missing_ok=True)
            (blobs / key).unlink(missing_ok=True)
            with db() as c:
                c.execute('DELETE FROM files WHERE id=?', (key,))
            raise
        finally:
            active.discard(key)

    def clean_name(value):
        name = value.replace('\\', '/').rsplit('/', 1)[-1].strip()
        if not name or len(name.encode()) > 240 or name in ('.', '..') or any(ord(c) < 32 for c in name):
            raise HTTPException(400, 'Invalid filename')
        return name

    @app.post('/api/uploads', status_code=201)
    def start_upload(body: UploadStart, session=Depends(auth)):
        name = clean_name(body.name)
        if body.size > max_file:
            raise HTTPException(413, 'File exceeds size limit')
        key = secrets.token_hex(16)
        with db() as c:
            used = c.execute('SELECT COALESCE(SUM(size),0) FROM files').fetchone()[0]
            if used + body.size > quota:
                raise HTTPException(507, 'Server storage quota exceeded')
            (blobs / (key + '.part')).touch()
            c.execute('INSERT INTO files VALUES(?,?,?,?,?,?,?,0)',
                      (key, name, body.size, '', session['device'], clock(), clock() + 3600))
        return {'id': key, 'offset': 0, 'chunk_bytes': 256 * 1024}

    @app.put('/api/uploads/{key}')
    async def append_upload(key: str, request: Request, offset: int, session=Depends(auth)):
        data = bytearray()
        async for chunk in request.stream():
            data.extend(chunk)
            if len(data) > 1024 * 1024:
                raise HTTPException(413, 'Chunk exceeds 1 MiB')
        def write_chunk():
            with db() as c:
                row = c.execute('SELECT * FROM files WHERE id=? AND ready=0 AND expires>?', (key, clock())).fetchone()
                if row is None:
                    raise HTTPException(404, 'Upload missing or expired')
                path = blobs / (row['id'] + '.part')
                if offset != path.stat().st_size:
                    raise HTTPException(409, 'Upload offset changed')
                if offset + len(data) > row['size']:
                    raise HTTPException(413, 'Upload exceeds declared size')
                with path.open('ab') as out:
                    out.write(data)
                c.execute('UPDATE files SET expires=? WHERE id=?', (clock() + 3600, key))
            return {'offset': offset + len(data)}
        return await asyncio.to_thread(write_chunk)

    @app.post('/api/uploads/{key}/complete')
    def complete_upload(key: str, session=Depends(auth)):
        with db() as c:
            row = c.execute('SELECT * FROM files WHERE id=? AND ready=0 AND expires>?', (key, clock())).fetchone()
            if row is None:
                raise HTTPException(404, 'Upload missing or expired')
            path = blobs / (row['id'] + '.part')
            if path.stat().st_size != row['size']:
                raise HTTPException(409, 'Upload incomplete')
            with path.open('rb') as handle:
                sha = hashlib.file_digest(handle, 'sha256').hexdigest()
            path.replace(blobs / row['id'])
            now = clock()
            c.execute('UPDATE files SET sha256=?,ready=1,created=?,expires=? WHERE id=?',
                      (sha, now, now + TTL, key))
        return {'id': key, 'sha256': sha, 'expires': now + TTL}

    @app.delete('/api/uploads/{key}')
    def cancel_upload(key: str, session=Depends(auth)):
        with db() as c:
            row = c.execute('SELECT id FROM files WHERE id=? AND ready=0', (key,)).fetchone()
            if row:
                (blobs / (row['id'] + '.part')).unlink(missing_ok=True)
                c.execute('DELETE FROM files WHERE id=?', (key,))
        return {'ok': True}

    @app.get('/api/files/{key}')
    def download(key: str, session=Depends(auth)):
        with db() as c:
            row = c.execute('SELECT * FROM files WHERE id=? AND ready=1 AND expires>?',
                            (key, clock())).fetchone()
            if row is None:
                raise HTTPException(404, 'File missing or expired')
            try:
                handle = (blobs / row['id']).open('rb')
            except FileNotFoundError:
                raise HTTPException(404, 'File missing')
        def chunks():
            try:
                while data := handle.read(256 * 1024):
                    yield data
            finally:
                handle.close()
        return StreamingResponse(chunks(), media_type='application/octet-stream', headers={
            'Content-Length': str(row['size']),
            'Content-Disposition': "attachment; filename*=UTF-8''" + quote(row['name'], safe=''),
            'X-Checksum-SHA256': row['sha256'],
        }, background=BackgroundTask(handle.close))

    @app.delete('/api/files/{key}')
    def delete(key: str, session=Depends(auth)):
        with db() as c:
            row = c.execute('SELECT id FROM files WHERE id=? AND ready=1', (key,)).fetchone()
            if row is None:
                raise HTTPException(404, 'File missing')
            (blobs / row['id']).unlink(missing_ok=True)
            c.execute('DELETE FROM files WHERE id=?', (key,))
        return {'ok': True}

    @app.put('/api/clipboard')
    def clipboard(body: Clip, session=Depends(auth)):
        with db() as c:
            current = c.execute('SELECT version FROM clipboard WHERE id=1').fetchone()[0]
            if current != body.expected_version:
                raise HTTPException(409, 'Clipboard changed; sync and retry')
            c.execute('UPDATE clipboard SET text=?,device=?,version=version+1,expires=? WHERE id=1',
                      (body.text, session['device'], clock() + TTL))
        return {'version': current + 1}

    web_root = Path(__file__).parent / 'web'
    downloads = Path(__file__).parent / 'downloads'

    @app.get('/')
    def web_index():
        return FileResponse(web_root / 'index.html', media_type='text/html')

    @app.get('/downloads/FileRelay-android.apk')
    def android_download():
        path = downloads / 'FileRelay-android.apk'
        if not path.exists():
            raise HTTPException(404, 'Android package is not available yet')
        return FileResponse(path, media_type='application/vnd.android.package-archive', filename=path.name)

    if web_root.is_dir():
        app.mount('/web', StaticFiles(directory=web_root), name='web')

    app.state.purge = purge
    return app
