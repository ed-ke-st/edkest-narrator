// Run Studio's passage list on a small stand-in page, without launching Electron.
const {readFileSync}=require('node:fs')
const assert=require('node:assert/strict')
const code=readFileSync(__dirname+'/../desktop/app/studio.js','utf8')
const start=code.indexOf("$('passages').onclick")
const block=code.slice(start,code.indexOf("document.addEventListener('selectionchange',()=>{if(data",start))
class Element{
  constructor(tag){this.tag=tag;this.children=[];this.attributes={}}
  setAttribute(k,v){this.attributes[k]=v}
  append(...items){this.children.push(...items)}
  replaceChildren(...items){this.children=items}
  showModal(){this.open=true}
  close(){this.open=false}
}
const elements={},$=id=>elements[id]??=new Element(id)
const p={lang:'en',index:0,scripts:{en:['Same line.\n\nSame line.','Another chapter.']}}
const passages=[{text:'Same line.',occurrence:0},{text:'Same line.',occurrence:1}]
const calls=[]
const scope={
  $,document:{createElement:tag=>new Element(tag)},Option:function(text,value){this.text=text;this.value=value},
  project:()=>p,texts:()=>p.scripts[p.lang],assignments:()=>[],sample:()=>({name:'Voice'}),data:{voices:[]},busy:false,
  api:{plan:async request=>{assert.equal(request.text,p.scripts.en[0]);return {passages,assignments:[]}}},
  generate:(mode,passage)=>calls.push([mode,passage]),save(){},problem:message=>{throw Error(message)}
}
Function(...Object.keys(scope),block)(...Object.values(scope))
;(async()=>{
  const open=async()=>{
    await $('passages').onclick()
    return $('passageList').children.map(row=>row.children[2].children)
  }
  const [first,second]=await open()
  second[0].onclick()
  assert.equal($('passageVoices').open,false)
  first[1].onclick()
  assert.deepEqual(calls,[['passage',{onlyIndex:1,format:'wav'}],['passage',{onlyIndex:0,format:'mp3'}]])
  // A list left open from before an edit or a chapter change must not export the wrong line.
  const stale=(await open())[1][0]
  p.index=1
  stale.onclick()
  p.index=0
  p.scripts.en[0]+=' Edited.'
  stale.onclick()
  assert.equal(calls.length,2)
  console.log('Single passage export from a chapter with repeated lines passed.')
})().catch(e=>{console.error(e);process.exit(1)})
