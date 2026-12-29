// Test the same WAV writer used by the desktop recorder, without a microphone.
const {readFileSync}=require('node:fs')
const assert=require('node:assert/strict')
const code=readFileSync(__dirname+'/../desktop/app/studio.js','utf8')
const wav=Function(code.slice(code.indexOf('function wav(audio)'),code.indexOf('async function review'))+';return wav')()
const signal=Float32Array.from({length:24000*10},(_,i)=>.3*Math.sin(i/9))
const fake={length:signal.length,numberOfChannels:1,getChannelData:()=>signal}
const audio=wav(fake)
assert.equal(Buffer.from(audio).toString('ascii',0,4),'RIFF')
assert.equal(audio.byteLength,480044)
assert.equal(new DataView(audio.buffer).getUint32(24,true),24000)
signal.fill(0)
assert.throws(()=>wav(fake),/quiet/)
console.log('WAV encoding and silence check passed.')
