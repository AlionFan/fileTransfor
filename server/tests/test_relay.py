import hashlib
from concurrent.futures import ThreadPoolExecutor

import pytest
from fastapi.testclient import TestClient

from server.app import create_app


@pytest.fixture
def relay(tmp_path):
    now = [1_800_000_000.0]
    app = create_app(tmp_path, 'owner', 'test-password-long', clock=lambda: now[0],
                     max_file_bytes=1024, quota_bytes=2048)
    with TestClient(app) as client:
        token = client.post('/api/login', json={
            'username': 'owner', 'password': 'test-password-long', 'device': 'Ubuntu',
        }).json()['token']
        client.headers['Authorization'] = 'Bearer ' + token
        yield client, now, app, tmp_path


def test_cross_device_roundtrip_and_logout(relay):
    c, _, _, _ = relay
    data = b'hello from Ubuntu\x00' * 15
    upload = c.put('/api/files', params={'name': '测试.txt'}, content=data)
    assert upload.status_code == 201
    key = upload.json()['id']
    token = c.post('/api/login', json={
        'username': 'owner', 'password': 'test-password-long', 'device': 'Android',
    }).json()['token']
    c.headers['Authorization'] = 'Bearer ' + token
    files = c.get('/api/sync').json()['files']
    assert files[0]['name'] == '测试.txt'
    assert files[0]['device'] == 'Ubuntu'
    response = c.get('/api/files/' + key)
    assert response.content == data
    assert response.headers['x-checksum-sha256'] == hashlib.sha256(data).hexdigest()
    assert c.post('/api/logout').status_code == 200
    assert c.get('/api/sync').status_code == 401


def test_expiry_enforced_before_cleaner_and_disk_cleanup(relay):
    c, now, app, root = relay
    key = c.put('/api/files', params={'name': 'a'}, content=b'payload').json()['id']
    now[0] += 86400
    assert c.get('/api/sync').json()['files'] == []
    assert c.get('/api/files/' + key).status_code == 404
    assert (root / 'blobs' / key).exists()
    app.state.purge()
    assert not (root / 'blobs' / key).exists()


def test_clipboard_conflict_and_tombstone(relay):
    c, now, app, _ = relay
    payload = {'text': '你好', 'device': 'spoofed', 'expected_version': 0}
    assert c.put('/api/clipboard', json=payload).json()['version'] == 1
    assert c.put('/api/clipboard', json=payload).status_code == 409
    clip = c.get('/api/sync').json()['clipboard']
    assert clip['text'] == '你好' and clip['device'] == 'Ubuntu'
    now[0] += 86400
    clip = c.get('/api/sync').json()['clipboard']
    assert clip['text'] is None and clip['version'] == 2
    app.state.purge()
    assert c.get('/api/sync').json()['clipboard']['version'] == 2


def test_limits_empty_file_and_delete(relay):
    c, _, _, root = relay
    assert c.put('/api/files', params={'name': 'a'}, content=b'x' * 1025).status_code == 413
    assert not list((root / 'blobs').iterdir())
    keys = [c.put('/api/files', params={'name': 'a'}, content=b'x' * 1024).json()['id'] for _ in range(2)]
    assert c.put('/api/files', params={'name': 'a'}, content=b'x').status_code == 507
    assert c.delete('/api/files/' + keys[0]).status_code == 200
    result = c.put('/api/files', params={'name': 'empty'}, content=b'')
    assert result.status_code == 201
    assert c.get('/api/files/' + result.json()['id']).content == b''


def test_auth_path_and_rate_limit(relay):
    c, _, _, _ = relay
    assert c.get('/api/sync', headers={'Authorization': ''}).status_code == 401
    assert c.put('/api/files', params={'name': '..'}, content=b'a').status_code == 400
    key = c.put('/api/files', params={'name': '../../name.txt'}, content=b'a').json()['id']
    assert c.get('/api/sync').json()['files'][0]['name'] == 'name.txt'
    assert c.delete('/api/files/' + key).status_code == 200
    for _ in range(4):
        assert c.post('/api/login', json={'username': 'owner', 'password': 'wrong', 'device': 'x'}).status_code == 401
    assert c.post('/api/login', json={'username': 'owner', 'password': 'wrong', 'device': 'x'}).status_code == 429


def test_atomic_clipboard_compare_and_swap(relay):
    c, _, _, _ = relay
    def put(i):
        return c.put('/api/clipboard', json={'text': str(i), 'device': 'x', 'expected_version': 0}).status_code
    with ThreadPoolExecutor(max_workers=4) as pool:
        statuses = list(pool.map(put, range(4)))
    assert statuses.count(200) == 1
    assert statuses.count(409) == 3


def test_stream_limit_cleans_partial_upload(relay):
    c, _, _, root = relay
    response = c.put('/api/files', params={'name': 'stream'}, content=iter([b'x' * 600, b'y' * 600]))
    assert response.status_code == 413
    assert c.get('/api/sync').json()['files'] == []
    assert not list((root / 'blobs').iterdir())


def test_session_expiration_and_restart_recovery(relay):
    c, now, _, root = relay
    now[0] += 30 * 86400
    assert c.get('/api/sync').status_code == 401
    (root / 'blobs' / 'orphan.part').write_bytes(b'aborted')
    app2 = create_app(root, 'owner', 'test-password-long', clock=lambda: now[0])
    with TestClient(app2):
        app2.state.purge()
        assert not (root / 'blobs' / 'orphan.part').exists()


def test_web_login_cookie_csrf_and_static_ui(relay):
    c, _, _, _ = relay
    c.headers.pop('Authorization')
    credentials = {'username': 'owner', 'password': 'test-password-long', 'device': 'Mac browser'}
    assert c.post('/api/web/login', json=credentials).status_code == 403
    assert c.post('/api/web/login', json=credentials, headers={'X-Relay-Web': '1', 'Origin': 'https://evil.example'}).status_code == 403
    response = c.post('/api/web/login', json=credentials, headers={'X-Relay-Web': '1'})
    assert response.status_code == 200
    assert 'token' not in response.json()
    assert 'HttpOnly' in response.headers['set-cookie']
    assert 'SameSite=strict' in response.headers['set-cookie']
    assert c.get('/api/sync').status_code == 200
    assert c.put('/api/clipboard', json={'text': 'csrf', 'device': 'x', 'expected_version': 0}).status_code == 403
    assert c.get('/').status_code == 200
    assert 'script-src' in c.get('/').headers['content-security-policy']
    assert c.get('/web/app.js').status_code == 200
    assert c.get('/web/../../app.py').status_code == 404
    assert c.post('/api/logout', headers={'X-Relay-Web': '1'}).status_code == 200
    assert c.get('/api/sync').status_code == 401


def test_chunked_upload_order_finalization_and_quota(relay):
    c, now, _, _ = relay
    start = c.post('/api/uploads', json={'name': 'chunked.txt', 'size': 1024})
    assert start.status_code == 201
    key = start.json()['id']
    assert c.get('/api/sync').json()['files'] == []
    assert c.post(f'/api/uploads/{key}/complete').status_code == 409
    assert c.put(f'/api/uploads/{key}?offset=1', content=b'a').status_code == 409
    assert c.put(f'/api/uploads/{key}?offset=0', content=b'a' * 512).json()['offset'] == 512
    assert c.put(f'/api/uploads/{key}?offset=0', content=b'a').status_code == 409
    assert c.put(f'/api/uploads/{key}?offset=512', content=b'b' * 513).status_code == 413
    assert c.put(f'/api/uploads/{key}?offset=512', content=b'b' * 512).status_code == 200
    now[0] += 60
    complete = c.post(f'/api/uploads/{key}/complete')
    assert complete.status_code == 200
    assert complete.json()['expires'] == now[0] + 86400
    assert c.get(f'/api/files/{key}').content == b'a' * 512 + b'b' * 512
    assert c.post('/api/uploads', json={'name': 'large', 'size': 1025}).status_code == 413
    other = c.post('/api/uploads', json={'name': 'pending', 'size': 1024}).json()['id']
    assert c.post('/api/uploads', json={'name': 'full', 'size': 1}).status_code == 507
    assert c.delete(f'/api/uploads/{other}').status_code == 200
    assert c.post('/api/uploads', json={'name': 'free', 'size': 1}).status_code == 201


def test_chunk_expiry_cleanup_and_empty_file(relay):
    c, now, app, root = relay
    key = c.post('/api/uploads', json={'name': 'empty', 'size': 0}).json()['id']
    assert c.post(f'/api/uploads/{key}/complete').status_code == 200
    assert c.get(f'/api/files/{key}').content == b''
    key = c.post('/api/uploads', json={'name': 'aborted', 'size': 10}).json()['id']
    now[0] += 3601
    assert c.put(f'/api/uploads/{key}?offset=0', content=b'a').status_code == 404
    app.state.purge()
    assert not (root / 'blobs' / (key + '.part')).exists()


def test_configured_nine_character_password(tmp_path):
    password = 'test..123'
    with TestClient(create_app(tmp_path, 'owner', password)) as c:
        response = c.post('/api/login', json={'username': 'owner', 'password': password, 'device': 'test'})
        assert response.status_code == 200
