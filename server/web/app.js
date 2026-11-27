'use strict';
const $ = (id) => document.getElementById(id);
const state = {signedIn:false, generation:0, syncing:false, files:[], clip:null, version:0, quota:0, maxFile:0, uploading:false, abort:false, xhr:null, snapshotKey:'', clockOffset:0};
let toastTimer;
const storage = {
  get(key, fallback='') {try {return localStorage.getItem(key) || fallback;} catch {return fallback;}},
  set(key,value) {try {localStorage.setItem(key,value);} catch {}}
};
$('username').value = storage.get('relay_username','admin');
$('device').value = storage.get('relay_device', /Mac/.test(navigator.userAgent) ? '我的 Mac 网页' : /Android/.test(navigator.userAgent) ? 'Android 网页' : '我的 Ubuntu 网页');
function toast(message) { clearTimeout(toastTimer); $('toast').textContent=message; $('toast').hidden=false; toastTimer=setTimeout(()=>$('toast').hidden=true,6000); }
function showLogin() {
  state.generation++; state.signedIn=false; state.files=[]; state.clip=null; state.snapshotKey='';
  $('workspace').hidden=true; $('login-panel').hidden=false; $('logout').hidden=true;
  $('file-list').replaceChildren(); $('remote-text').textContent='服务器暂无文本';
  $('clipboard-text').value='';
}
function showWorkspace() {
  state.signedIn=true; $('workspace').hidden=false; $('login-panel').hidden=true;
  $('logout').hidden=false; $('device-label').textContent=storage.get('relay_device','网页设备');
}
function errorMessage(status, detail) {
  const known={401:'登录已过期，请重新登录',403:'请求被拒绝，请刷新页面后重试',409:'内容已发生变化，请刷新后重试',413:'文件或文本超过服务器限制',429:'登录尝试过于频繁，请稍后再试',507:'服务器可用容量不足，请删除文件后重试'};
  if(status===401 && !state.signedIn) return '用户名或密码不正确，或会话已过期';
  return known[status] || `操作失败（${status}）：${typeof detail==='string' ? detail : '请稍后重试'}`;
}
async function api(path, options={}) {
  const generation=state.generation; const controller=new AbortController(); const timer=setTimeout(()=>controller.abort(),path.endsWith('/complete')?120000:30000);
  try {
    const response=await fetch(path,{credentials:'same-origin',...options,headers:{'X-Relay-Web':'1',...(options.body ? {'Content-Type':'application/json'} : {}),...options.headers},signal:controller.signal});
    const data=await response.json();
    if(!response.ok) { if(response.status===401 && state.signedIn && generation===state.generation) showLogin(); const error=new Error(errorMessage(response.status,data.detail)); error.status=response.status; throw error; }
    return data;
  } catch(error) {
    if(error.name==='AbortError') throw new Error('连接超时，请检查网络后重试');
    if(error instanceof TypeError) throw new Error('无法连接服务器，将在网络恢复后重试');
    throw error;
  } finally {clearTimeout(timer);}
}
function bytes(size) {if(size<1024)return `${size} B`;if(size<1024**2)return `${(size/1024).toFixed(1)} KB`;if(size<1024**3)return `${(size/1024**2).toFixed(1)} MB`;return `${(size/1024**3).toFixed(1)} GB`;}
function expireAt(value) { return new Intl.DateTimeFormat('zh-CN',{month:'numeric',day:'numeric',hour:'2-digit',minute:'2-digit',hour12:false}).format(new Date(value*1000))+' 到期'; }
function renderFiles() {
  const key=JSON.stringify(state.files);
  if(state.snapshotKey===key)return;
  state.snapshotKey=key;
  const rows=state.files.map(file=>{
    const row=document.createElement('div');row.className='file-row';
    const icon=document.createElement('span');icon.className='file-icon';icon.textContent=(file.name.split('.').at(-1)||'FILE').slice(0,4).toUpperCase();
    const info=document.createElement('div');info.className='file-info';
    const name=document.createElement('div');name.className='file-name';name.textContent=file.name;
    const details=document.createElement('div');details.className='file-details';details.textContent=`${bytes(file.size)} · ${file.device} · ${expireAt(file.expires)}`;
    info.append(name,details);
    const actions=document.createElement('div');actions.className='file-actions';
    const download=document.createElement('a');download.href=`/api/files/${encodeURIComponent(file.id)}`;download.download=file.name;download.title=`下载 ${file.name}`;download.setAttribute('aria-label',download.title);download.textContent='↓';
    const remove=document.createElement('button');remove.type='button';remove.title=`删除 ${file.name}`;remove.setAttribute('aria-label',remove.title);remove.textContent='×';remove.addEventListener('click',()=>confirmDelete(file));
    actions.append(download,remove);row.append(icon,info,actions);return row;
  });
  $('file-list').replaceChildren(...rows);$('empty-files').hidden=state.files.length>0;
  $('file-count').textContent=String(state.files.length);
}
async function sync({initial=false}={}) {
  if(state.syncing)return;
  state.syncing=true; const generation=state.generation;
  try {
    const data=await api('/api/sync');
    if(generation!==state.generation)return;
    if(!state.signedIn)showWorkspace();
    state.files=data.files;state.quota=data.quota_bytes;state.maxFile=data.max_file_bytes;
    state.clip=data.clipboard.text;state.version=data.clipboard.version;
    state.clockOffset=data.server_time*1000-Date.now();
    renderFiles();
    $('file-limit').textContent=`单文件最多 ${bytes(state.maxFile)}`;
    const total=state.files.reduce((sum,file)=>sum+file.size,0);
    $('capacity').textContent=`已存储 ${bytes(total)} / ${bytes(state.quota)}`;
    const remoteText=state.clip===null?'服务器暂无文本':state.clip===''?'（空文本）':state.clip;
    if($('remote-text').textContent!==remoteText)$('remote-text').textContent=remoteText;
    $('clip-source').textContent=data.clipboard.device?`来自 ${data.clipboard.device}`:'远端最新文本';
    $('clip-version').textContent=state.clip===null?'':`v${state.version}`;
    $('copy-remote').disabled=state.clip===null;
    $('status-dot').classList.add('online');$('connection-status').textContent='已连接 · 每 3 秒同步';
  } catch(error) {
    if(initial && error.status===401){showLogin();return;}
    $('status-dot').classList.remove('online');$('connection-status').textContent='连接中断 · 正在重试';
    if(!initial && error.status===401)toast(error.message);
  } finally {state.syncing=false;}
}
$('login-form').addEventListener('submit',async event=>{
  event.preventDefault();$('login-submit').disabled=true;$('login-error').textContent='';
  const device=$('device').value.trim();const username=$('username').value.trim();
  try {
    await api('/api/web/login',{method:'POST',body:JSON.stringify({username,password:$('password').value,device})});
    storage.set('relay_device',device);storage.set('relay_username',username);$('password').value='';
    state.generation++;showWorkspace();await sync();
  } catch(error) {$('login-error').textContent=error.message;}
  finally {$('login-submit').disabled=false;}
});
$('logout').addEventListener('click',async()=>{
  if(state.uploading){toast('请先完成或取消当前上传');return;}
  try {await api('/api/logout',{method:'POST'});showLogin();} catch(error){toast(error.message);}
});
$('refresh').addEventListener('click',()=>sync());
$('copy-remote').addEventListener('click',async()=>{
  if(state.clip===null)return;
  try {await navigator.clipboard.writeText(state.clip);toast('已复制到本机剪贴板');}
  catch {toast('浏览器未允许复制，请选中上方文本后手动复制');}
});
$('read-clipboard').addEventListener('click',async()=>{
  try {$('clipboard-text').value=await navigator.clipboard.readText();toast('已读取，点击发送同步到其他设备');}
  catch {toast('浏览器未允许读取，请直接粘贴到输入框');$('clipboard-text').focus();}
});
$('send-clipboard').addEventListener('click',async()=>{
  const text=$('clipboard-text').value;
  if(Array.from(text).length>100000){toast('文本最多支持 100000 字符');return;}
  $('send-clipboard').disabled=true;
  try {await api('/api/clipboard',{method:'PUT',body:JSON.stringify({text,device:storage.get('relay_device','网页设备'),expected_version:state.version})});await sync();toast('文本已同步到服务器');}
  catch(error){await sync();toast(error.status===409?'其他设备已更新文本，请查看最新内容后重新发送':error.message);}
  finally{$('send-clipboard').disabled=false;}
});
let deleting=null;
function confirmDelete(file) {deleting=file;$('delete-name').textContent=file.name;$('delete-dialog').showModal();}
$('delete-cancel').addEventListener('click',()=>$('delete-dialog').close());
$('delete-confirm').addEventListener('click',async()=>{
  if(!deleting)return;$('delete-confirm').disabled=true;
  try {await api(`/api/files/${encodeURIComponent(deleting.id)}`,{method:'DELETE'});$('delete-dialog').close();await sync();toast('服务器文件已删除');}
  catch(error){toast(error.message);}finally{$('delete-confirm').disabled=false;}
});
function putChunk(id,offset,blob,total) {
  return new Promise((resolve,reject)=>{
    const xhr=new XMLHttpRequest();state.xhr=xhr;
    xhr.open('PUT',`/api/uploads/${encodeURIComponent(id)}?offset=${offset}`);xhr.timeout=55000;
    xhr.setRequestHeader('X-Relay-Web','1');xhr.setRequestHeader('Content-Type','application/octet-stream');
    xhr.upload.onprogress=e=>{$('progress').value=Math.min(100,100*(offset+e.loaded)/Math.max(total,1));};
    xhr.onload=()=>{
      let result={};try{result=JSON.parse(xhr.responseText);}catch{}
      if(xhr.status>=200&&xhr.status<300)resolve(result);
      else reject(new Error(errorMessage(xhr.status,result.detail)));
    };
    xhr.onerror=()=>reject(new Error('网络中断，文件未上传完成，请重试'));
    xhr.ontimeout=()=>reject(new Error('上传超时，请检查网络后重试'));
    xhr.onabort=()=>reject(new Error('已取消上传'));
    xhr.send(blob);
  });
}
async function uploadFiles(files) {
  if(!state.signedIn){toast('请先登录');return;}
  if(state.uploading){toast('请等待当前上传完成');return;}
  if(!files.length)return;
  state.uploading=true;state.abort=false;$('upload-progress').hidden=false;
  $('select-files').disabled=true;$('drop-zone').disabled=true;
  try {
    for(let i=0;i<files.length;i++) {
      if(state.abort)break;
      const file=files[i];let id=null;
      $('transfer-label').textContent=`${i+1}/${files.length} · ${file.name}`;$('progress').value=0;
      if(file.size>state.maxFile){toast(`${file.name} 超过单文件 ${bytes(state.maxFile)} 限制`);continue;}
      try {
        const start=await api('/api/uploads',{method:'POST',body:JSON.stringify({name:file.name,size:file.size})});id=start.id;
        let offset=0;
        while(offset<file.size) {
          if(state.abort)throw new Error('已取消上传');
          const end=Math.min(offset+start.chunk_bytes,file.size);
          const result=await putChunk(id,offset,file.slice(offset,end),file.size);offset=result.offset;
        }
        if(state.abort)throw new Error('已取消上传');
        await api(`/api/uploads/${id}/complete`,{method:'POST'});id=null;
        await sync();toast(`${file.name} 上传完成，服务器保留 24 小时`);
      } finally {
        if(id) {try {await api(`/api/uploads/${id}`,{method:'DELETE'});}catch{}}
      }
    }
  } catch(error){toast(error.message);}
  finally {state.uploading=false;state.xhr=null;$('upload-progress').hidden=true;$('select-files').disabled=false;$('drop-zone').disabled=false;$('file-input').value='';await sync();}
}
$('select-files').addEventListener('click',()=>$('file-input').click());
$('drop-zone').addEventListener('click',()=>$('file-input').click());
$('file-input').addEventListener('change',()=>uploadFiles(Array.from($('file-input').files)));
$('cancel-upload').addEventListener('click',()=>{state.abort=true;state.xhr?.abort();});
for(const type of ['dragenter','dragover'])$('drop-zone').addEventListener(type,event=>{event.preventDefault();$('drop-zone').classList.add('dragging');});
for(const type of ['dragleave','drop'])$('drop-zone').addEventListener(type,event=>{event.preventDefault();$('drop-zone').classList.remove('dragging');});
$('drop-zone').addEventListener('drop',event=>uploadFiles(Array.from(event.dataTransfer.files)));
window.addEventListener('dragover',event=>event.preventDefault());
window.addEventListener('drop',event=>event.preventDefault());
window.addEventListener('beforeunload',event=>{if(state.uploading){event.preventDefault();event.returnValue='';}});
document.addEventListener('visibilitychange',()=>{if(!document.hidden&&state.signedIn)sync();});
window.addEventListener('online',()=>{if(state.signedIn)sync();});
setInterval(()=>{if(state.signedIn&&!document.hidden)sync();},3000);
void sync({initial:true});
