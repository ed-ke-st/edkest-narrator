const {contextBridge, ipcRenderer}=require('electron')
const api={}
for(const op of ['init','save','record','voice','permission','plan','start','stop','history','listen','reveal','exportFile']){
  api[op]=(...args)=>ipcRenderer.invoke(op,...args)
}
api.onProgress=cb=>{ipcRenderer.on('progress',(_,p)=>cb(p))}
contextBridge.exposeInMainWorld('studio',api)
