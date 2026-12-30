'use strict'
;(function(root){
  const SOLFEGE_HOLD={
    do:'d — ohhh',re:'r — ehhh',mi:'m — eeee',fa:'f — ahhh',
    so:'s — ohhh',la:'l — ahhh',ti:'t — eeee'
  }
  const VOWELS='aeiouyаеиоуыэюяё'

  function framePitch(frame,rate){
    const minLag=Math.max(2,Math.floor(rate/1000))
    const maxLag=Math.floor(rate/70)
    const win=frame.length-maxLag
    if(win<=maxLag/2||maxLag<=minLag)return null
    const diff=new Float64Array(maxLag+1).fill(1)
    let running=0
    for(let lag=1;lag<=maxLag;lag++){
      let sum=0
      for(let i=0;i<win;i++){const d=frame[i]-frame[i+lag];sum+=d*d}
      running+=sum
      diff[lag]=running>0?(sum*lag)/running:1
    }
    for(let lag=minLag;lag<=maxLag;lag++){
      if(diff[lag]>=0.15)continue
      while(lag+1<=maxLag&&diff[lag+1]<diff[lag])lag++
      let exact=lag
      if(lag>1&&lag<maxLag){
        const a=diff[lag-1],b=diff[lag],c=diff[lag+1],curve=a-2*b+c
        if(curve>0)exact+=0.5*(a-c)/curve
      }
      return rate/exact
    }
    return null
  }

  function halved(samples,rate){
    if(rate<32000)return [samples,rate]
    const out=new Float32Array(samples.length>>1)
    for(let i=0;i<out.length;i++)out[i]=(samples[2*i]+samples[2*i+1])/2
    return [out,rate/2]
  }

  function framePower(frame){
    let sum=0
    for(let i=0;i<frame.length;i++)sum+=frame[i]*frame[i]
    return frame.length?sum/frame.length:0
  }

  function livePitch(samples,rate){
    const [audio,r]=halved(samples,rate)
    const size=Math.floor(r*0.045)
    if(size<=0||audio.length<size)return null
    const frame=audio.subarray(audio.length-size)
    if(framePower(frame)<=0.0001)return null
    const hz=framePitch(frame,r)
    return hz?69+12*Math.log2(hz/440):null
  }

  function pitchOffset(midi,target){
    let d=(midi-target)%12
    if(d>=6)d-=12
    else if(d<-6)d+=12
    return d
  }

  function gradeTake(samples,rate,target,tolerance){
    for(let i=0;i<samples.length;i++){
      if(Math.abs(samples[i])>=0.99){
        return {passed:false,silent:false,cents:null,message:'Too loud. Move back from the microphone a little.'}
      }
    }
    const [audio,r]=halved(samples,rate)
    const size=Math.floor(r*0.045),hop=Math.floor(r*0.02)
    const pitches=[]
    let heard=false
    for(let start=0;size>0&&start+size<=audio.length;start+=hop){
      const frame=audio.subarray(start,start+size)
      if(framePower(frame)>0.0001){
        heard=true
        const hz=framePitch(frame,r)
        if(hz)pitches.push(69+12*Math.log2(hz/440))
      }
    }
    if(!heard){
      return {passed:false,silent:true,cents:null,message:"I couldn't hear you. Sing a bit louder."}
    }
    if(pitches.length*0.02<0.6){
      return {passed:false,silent:false,cents:null,message:'Hold the vowel longer and more clearly.'}
    }
    const edge=pitches.length>>3
    const held=pitches.slice(edge,pitches.length-edge)
    const middleOf=arr=>{const s=arr.slice().sort((a,b)=>a-b);return s[s.length>>1]}
    const anchor=Math.round(middleOf(held))
    const folded=held.map(p=>pitchOffset(p,anchor))
    const middle=middleOf(folded)
    const wobble=middleOf(folded.map(p=>Math.abs(p-middle)))*100
    let cents=null
    if(target!=null){
      cents=pitchOffset(anchor+middle,target)*100
      if(Math.abs(cents)>tolerance){
        return {passed:false,silent:false,cents,message:cents<0?'A little low. Aim higher.':'A little high. Aim lower.'}
      }
    }
    if(wobble>Math.max(tolerance,50)){
      return {passed:false,silent:false,cents,message:'Keep the note steadier.'}
    }
    return {passed:true,silent:false,cents,message:'Got it!'}
  }

  function holdText(lyric){
    const text=String(lyric||'').trim()
    if(!text)return '—'
    const lower=text.toLowerCase()
    if(Object.prototype.hasOwnProperty.call(SOLFEGE_HOLD,lower))return SOLFEGE_HOLD[lower]
    const chars=[...text]
    const at=chars.findIndex(c=>VOWELS.includes(c.toLowerCase()))
    if(at<0)return text+chars[chars.length-1].repeat(2)
    return chars.slice(0,at).join('')+chars[at].repeat(4)+chars.slice(at+1).join('')
  }

  function encodeMonoWav(samples,rate){
    const sr=Math.round(rate)
    const out=new Uint8Array(44+samples.length*2)
    const v=new DataView(out.buffer)
    const tag=(at,s)=>{for(let i=0;i<s.length;i++)out[at+i]=s.charCodeAt(i)}
    tag(0,'RIFF');v.setUint32(4,out.length-8,true);tag(8,'WAVEfmt ')
    v.setUint32(16,16,true);v.setUint16(20,1,true);v.setUint16(22,1,true)
    v.setUint32(24,sr,true);v.setUint32(28,sr*2,true);v.setUint16(32,2,true);v.setUint16(34,16,true)
    tag(36,'data');v.setUint32(40,samples.length*2,true)
    for(let i=0;i<samples.length;i++){
      const s=Math.max(-1,Math.min(1,samples[i]))
      v.setInt16(44+i*2,Math.round(s*32767),true)
    }
    return out
  }

  function songHasWords(s){
    if(!s)return false
    if(String(s.lyrics||'').trim())return true
    return (s.phrases||[]).some(p=>(p.notes||[]).some(n=>String(n.lyric||'').trim()))
  }

  function computeSongStepState({hasBacking,hasSinger,hasWords,hasMix,isOutdated}){
    const rendered=Boolean(hasMix&&!isOutdated)
    const steps=[
      {label:'Backing track',done:Boolean(hasBacking)},
      {label:'Singer',done:Boolean(hasSinger)},
      {label:'Words',done:Boolean(hasWords)},
      {label:'Render',done:rendered}
    ]
    const nextIndex=steps.findIndex(st=>!st.done)
    return {steps,nextIndex}
  }

  function missingSongSyllables(s,singerId,clips){
    const target=singerId||null
    const available=new Set((clips||[]).filter(c=>(c.singerId||null)===target).map(c=>String(c.lyric||'').trim().toLowerCase()))
    const seen=new Set(),out=[]
    for(const p of s?.phrases||[]){
      const owner=p.voiceClipId||s.defaultClipId||null
      if(owner!==target)continue
      for(const n of p.notes||[]){
        const text=String(n.lyric||'').trim()
        if(!text)continue
        const key=text.toLowerCase()
        if(available.has(key)||seen.has(key))continue
        seen.add(key);out.push(text)
      }
    }
    return out
  }

  const exportsObj={framePitch,halved,livePitch,pitchOffset,gradeTake,holdText,encodeMonoWav,songHasWords,computeSongStepState,missingSongSyllables}
  if(typeof module!=='undefined'&&module.exports)module.exports=exportsObj
  if(root)root.KaraokeTools=exportsObj
})(typeof globalThis!=='undefined'?globalThis:window)
