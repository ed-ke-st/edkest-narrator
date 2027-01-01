const {contextBridge, ipcRenderer}=require('electron')
const api={}
for(const op of [
  'init','copyMarkerPrompt','save','record','replaceVoice','voice','permission','plan','start','stop','history','listen','reveal','exportFile',
  'singSaveClip','singReplaceClip','singClip','singDeleteClip','singSaveBacking','singBacking','singRender','singSupplyClip','singRefineSeedVC','singStop','singAudio','singExport','singReveal',
  'singAnalyze','singRegions','singAlignRegions','singCleanClip','singTranscript','singMelody','singCompose','singMelodyPreview','singLyrics','singTiming','singReadPhone',
  'pickPath','runtimeStatus','runSetup'
]){
  api[op]=(...args)=>ipcRenderer.invoke(op,...args)
}
api.saveSync=s=>ipcRenderer.sendSync('saveSync',s)
api.onSingNeedClip=cb=>{ipcRenderer.on('singNeedClip',(_,p)=>cb(p))}
api.onProgress=cb=>{ipcRenderer.on('progress',(_,p)=>cb(p))}
api.onSetupLog=cb=>{ipcRenderer.on('setupLog',(_,text)=>cb(text))}
contextBridge.exposeInMainWorld('studio',api)
