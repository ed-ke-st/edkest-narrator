'use strict'
const zlib=require('node:zlib')

const MAX_UPLOAD_BYTES=140*1024*1024
const MAX_WAV_BYTES=120*1024*1024
const VALID_KINDS=new Set(['syllable','vowel','reading'])

function toBuffer(input){
  if(Buffer.isBuffer(input))return input
  if(input instanceof Uint8Array)return Buffer.from(input.buffer,input.byteOffset,input.byteLength)
  if(ArrayBuffer.isView(input))return Buffer.from(input.buffer,input.byteOffset,input.byteLength)
  if(input instanceof ArrayBuffer)return Buffer.from(input)
  throw Error("That isn't a valid recording.")
}

function extractWavFromZip(input){
  const buf=toBuffer(input)
  if(buf.length<22)throw Error('No recording was found in that zip.')
  const dv=new DataView(buf.buffer,buf.byteOffset,buf.byteLength)
  const minPos=Math.max(0,buf.length-65557)
  let eocd=-1
  for(let i=buf.length-22;i>=minPos;i--){
    if(dv.getUint32(i,true)===0x06054b50){eocd=i;break}
  }
  if(eocd<0)throw Error('No recording was found in that zip.')
  const count=dv.getUint16(eocd+10,true)
  const cdSize=dv.getUint32(eocd+12,true)
  const cdOffset=dv.getUint32(eocd+16,true)
  if(cdOffset+cdSize>buf.length)throw Error('The recording is cut off. Save it again on the phone.')

  let at=cdOffset
  for(let i=0;i<count;i++){
    if(at+46>buf.length||dv.getUint32(at,true)!==0x02014b50){
      throw Error('The recording is cut off. Save it again on the phone.')
    }
    const method=dv.getUint16(at+10,true)
    const expectedCrc=dv.getUint32(at+16,true)
    const compSize=dv.getUint32(at+20,true)
    const uncompSize=dv.getUint32(at+24,true)
    const nameLen=dv.getUint16(at+28,true)
    const extraLen=dv.getUint16(at+30,true)
    const commentLen=dv.getUint16(at+32,true)
    const localOffset=dv.getUint32(at+42,true)
    const entryEnd=at+46+nameLen+extraLen+commentLen
    if(entryEnd>buf.length)throw Error('The recording is cut off. Save it again on the phone.')
    const name=buf.subarray(at+46,at+46+nameLen).toString('utf8')
    at=entryEnd

    const base=name.split('/').pop()||''
    if(name.endsWith('/')||name.startsWith('__MACOSX/')||base.startsWith('._'))continue
    if(!base.toLowerCase().endsWith('.wav'))continue
    if(uncompSize<=44||uncompSize>MAX_WAV_BYTES)throw Error("That WAV isn't from the phone recorder.")
    if(localOffset+30>buf.length||dv.getUint32(localOffset,true)!==0x04034b50){
      throw Error('The recording is cut off. Save it again on the phone.')
    }
    const localNameLen=dv.getUint16(localOffset+26,true)
    const localExtraLen=dv.getUint16(localOffset+28,true)
    const dataStart=localOffset+30+localNameLen+localExtraLen
    if(dataStart+compSize>buf.length)throw Error('The recording is cut off. Save it again on the phone.')
    const compSlice=buf.subarray(dataStart,dataStart+compSize)
    let out
    if(method===0){
      out=Buffer.from(compSlice)
    }else if(method===8){
      try{out=zlib.inflateRawSync(compSlice,{maxOutputLength:uncompSize})}
      catch{throw Error('The recording is cut off. Save it again on the phone.')}
    }else{
      throw Error('No recording was found in that zip.')
    }
    if(out.length!==uncompSize||(zlib.crc32(out)>>>0)!==expectedCrc){
      throw Error('The recording is cut off. Save it again on the phone.')
    }
    return out
  }
  throw Error('No recording was found in that zip.')
}

function parsePhoneWAV(input){
  const buf=toBuffer(input)
  if(buf.length<=44||buf.toString('ascii',0,4)!=='RIFF'||buf.toString('ascii',8,12)!=='WAVE'){
    throw Error("That isn't a WAV file.")
  }
  const dv=new DataView(buf.buffer,buf.byteOffset,buf.byteLength)
  let mono16=false,rate=0,dataOffset=-1,sampleCount=0,takes=null
  let at=12
  while(at+8<=buf.length){
    const tag=buf.toString('ascii',at,at+4)
    const size=dv.getUint32(at+4,true)
    const body=at+8
    if(body+size>buf.length)throw Error('The recording is cut off. Save it again on the phone.')
    if(tag==='fmt '&&size>=16){
      const fmt=dv.getUint16(body,true)
      const channels=dv.getUint16(body+2,true)
      const sr=dv.getUint32(body+4,true)
      const bits=dv.getUint16(body+14,true)
      mono16=fmt===1&&channels===1&&bits===16
      rate=sr>=8000&&sr<=192000?sr:0
    }else if(tag==='data'){
      dataOffset=body
      sampleCount=Math.floor(size/2)
    }else if(tag==='edks'){
      let parsed
      try{parsed=JSON.parse(buf.subarray(body,body+size).toString('utf8'))}
      catch{throw Error('This WAV has no list of takes. Import a file saved by the phone recorder.')}
      if(Array.isArray(parsed?.segments))takes=parsed.segments
    }
    at=body+size+(size%2)
  }
  if(!mono16||!rate||dataOffset<0||sampleCount<=0){
    throw Error("That WAV isn't from the phone recorder.")
  }
  if(!Array.isArray(takes)||!takes.length){
    throw Error('This WAV has no list of takes. Import a file saved by the phone recorder.')
  }
  const clean=[]
  for(const t of takes){
    if(!t||typeof t!=='object'||typeof t.lyric!=='string'||!t.lyric.trim()
      ||!VALID_KINDS.has(t.kind)||!Number.isInteger(t.start)||!Number.isInteger(t.end)
      ||t.start<0||t.start>=t.end||t.end>sampleCount){
      throw Error("The list of takes doesn't match the audio.")
    }
    clean.push({
      lyric:t.lyric.trim(),
      kind:t.kind,
      text:typeof t.text==='string'?t.text:'',
      start:t.start,
      end:t.end
    })
  }
  return {buf,dv,rate,dataOffset,sampleCount,takes:clean}
}

function buildMono16Wav(pcmInt16,rate){
  const out=Buffer.allocUnsafe(44+pcmInt16.length*2)
  out.write('RIFF',0,'ascii')
  out.writeUInt32LE(36+pcmInt16.length*2,4)
  out.write('WAVEfmt ',8,'ascii')
  out.writeUInt32LE(16,16)
  out.writeUInt16LE(1,20)
  out.writeUInt16LE(1,22)
  out.writeUInt32LE(rate,24)
  out.writeUInt32LE(rate*2,28)
  out.writeUInt16LE(2,32)
  out.writeUInt16LE(16,34)
  out.write('data',36,'ascii')
  out.writeUInt32LE(pcmInt16.length*2,40)
  for(let i=0;i<pcmInt16.length;i++)out.writeInt16LE(pcmInt16[i],44+i*2)
  return out
}

function sliceTakeWav(parsed,take,maxSeconds,targetRate=null){
  const maxFrames=maxSeconds?Math.min(take.end-take.start,Math.round(maxSeconds*parsed.rate)):(take.end-take.start)
  const count=Math.max(1,maxFrames)
  const src=new Int16Array(count)
  for(let i=0;i<count;i++)src[i]=parsed.dv.getInt16(parsed.dataOffset+(take.start+i)*2,true)
  const dstRate=targetRate||parsed.rate
  if(dstRate===parsed.rate)return buildMono16Wav(src,parsed.rate)
  if(parsed.rate===dstRate*2){
    const half=new Int16Array(Math.floor(count/2))
    for(let i=0;i<half.length;i++)half[i]=Math.round((src[2*i]+src[2*i+1])/2)
    return buildMono16Wav(half,dstRate)
  }
  const outLen=Math.max(1,Math.round(count*dstRate/parsed.rate))
  const out=new Int16Array(outLen)
  const ratio=(count-1)/Math.max(1,outLen-1)
  for(let i=0;i<outLen;i++){
    const pos=i*ratio
    const lo=Math.floor(pos),hi=Math.min(count-1,lo+1),frac=pos-lo
    out[i]=Math.max(-32768,Math.min(32767,Math.round(src[lo]*(1-frac)+src[hi]*frac)))
  }
  return buildMono16Wav(out,dstRate)
}

function readPhonePayload({bytes,name=''}={}){
  if(!bytes)throw Error('Choose a phone recording file first.')
  const raw=toBuffer(bytes)
  if(raw.length<=44||raw.length>MAX_UPLOAD_BYTES){
    throw Error('Choose a phone recording file under 140 MB.')
  }
  const isZip=String(name||'').toLowerCase().endsWith('.zip')
    ||(raw.length>=4&&raw[0]===0x50&&raw[1]===0x4b&&raw[2]===0x03&&raw[3]===0x04)
  const wavBuf=isZip?extractWavFromZip(raw):raw
  const parsed=parsePhoneWAV(wavBuf)
  const takes=parsed.takes.map(take=>{
    const seconds=(take.end-take.start)/parsed.rate
    const wav=take.kind==='reading'
      ? sliceTakeWav(parsed,take,30,24000)
      : sliceTakeWav(parsed,take,10,parsed.rate>48000?24000:null)
    return {lyric:take.lyric,kind:take.kind,text:take.text,seconds,wav}
  })
  return {rate:parsed.rate,takes}
}

module.exports={extractWavFromZip,parsePhoneWAV,sliceTakeWav,readPhonePayload}
