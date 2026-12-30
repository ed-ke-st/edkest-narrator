// Phone recorder: pitch grading and the saved file, with synthetic tones.
const assert = require('node:assert')
const fs = require('node:fs')
const page = fs.readFileSync(require('node:path').join(__dirname, '..', 'web', 'karaoke.html'), 'utf8')
const mod = { exports: {} }
new Function('module', page.match(/<script>([\s\S]*)<\/script>/)[1])(mod)
const { gradeTake, buildWav, zipOne } = mod.exports
const rate = 48000
const sung = (hz, seconds) => Float32Array.from({ length: rate * seconds }, (_, i) => 0.3 * Math.sin(2 * Math.PI * hz * i / rate))
assert(gradeTake(sung(261.63, 2), rate, 60, 60).passed)
assert(gradeTake(sung(130.81, 2), rate, 60, 60).passed)
assert(gradeTake(sung(246.94, 2), rate, 60, 60).cents < -80)
assert(!gradeTake(sung(261.63, 0.3), rate, 60, 60).passed)
assert(gradeTake(sung(0, 2), rate, 60, 60).silent)
const takes = [
  { lyric: 'do', kind: 'syllable', pcm: Int16Array.from(sung(261.63, 1), v => v * 32767) },
  { lyric: 'reading', kind: 'reading', text: 'Привет, this is a reading.', pcm: Int16Array.from(sung(200, 4), v => v * 32767) },
]
const zip = zipOne('karaoke-test.wav', buildWav(takes, rate))
if (process.argv[2]) fs.writeFileSync(process.argv[2], zip)
console.log('Phone recorder grading and file format passed.')
