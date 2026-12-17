import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { existsSync } from 'node:fs'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { once } from 'node:events'

const chrome = process.env.CHROME_PATH ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
const source = new URL('../assets/foliate-js/src/', import.meta.url)
const load = name => readFile(new URL(name, source), 'utf8')

// Run the actual Foliate paginator on local text with no account, network
// endpoint or profile. Only machine-readable assertions leave the browser.
async function exercise() {
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
  const check = (ok, message) => { if (!ok) throw Error(message) }
  const calls = []
  const renderer = document.createElement('foliate-paginator')
  renderer.style.cssText = 'display:block;width:520px;height:410px'
  document.body.appendChild(renderer)
  for (const [key, value] of Object.entries({
    flow: 'paginated', gap: '5%', 'top-margin': '10px', 'bottom-margin': '10px',
    'max-column-count': 1, 'column-threshold': '720px',
  })) renderer.setAttribute(key, value)
  const chapter = n => {
    const html = '<!doctype html><style>p{break-inside:avoid;font:17px/1.3 serif}</style>' +
      Array.from({length: 90}, (_, i) =>
        '<p>Chapter ' + n + ', paragraph ' + i + '. The wind blew across the meadows and the lake.</p>').join('')
    return {load: () => URL.createObjectURL(new Blob([html], {type:'text/html'})),
      createDocument: () => new DOMParser().parseFromString(html, 'text/html')}
  }
  const book = {dir: 'ltr', sections:[chapter(1), chapter(2)]}
  renderer.open(book)
  window.reader = {view: {renderer, book}}
  let fail = false, paused = 0
  window.flutter_inappwebview = {callHandler: async (name, data) => {
    if (name === 'readingTranslationPaused') { paused++; return }
    calls.push(data)
    await wait(5)
    return fail ? null : data.parts.map(s => 'TRANS ' + s.slice(0, 25))
  }}
  await renderer.goTo({index:0})
  await wait(400)
  const doc = renderer.getContents()[0].doc
  const all = Array.from(doc.querySelectorAll('p'))
  const options = {id:1, mode:'bilingual', ahead:2, batchSize:12, context:0}
  const win = renderer.getTranslationWindow()
  const expected = all.filter(p => p.getBoundingClientRect().left < win.origin + win.size * 3)
    .map(p => p.textContent)
  check(calls.length === 0 && expected.length > 0 && expected.length < all.length,
    'invalid initial layout ' + JSON.stringify([win, expected.length, all.at(-1).getBoundingClientRect()]))
  window.setReadingTranslation(options)
  await wait(1400)
  const sent = () => calls.flatMap(c => c.parts)
  // Bilingual paragraphs can push the end of the window back during layout.
  const now = renderer.getTranslationWindow()
  const visible = all.filter(p => p.getBoundingClientRect().left < now.origin + now.size * 3)
  check(sent().length >= visible.length && sent().length <= expected.length &&
      sent().every((text, i) => text === expected[i]),
    'page window expected ' + visible.length + '..' + expected.length + ', got ' + sent().length)
  check(calls.every(c => c.context === '' && c.parts.length <= 12), 'leaked context')
  check(doc.querySelectorAll('.translated-text').length > 0, 'empty first page')
  check(!all.at(-1).querySelector('.translated-text'), 'translated beyond budget')
  await renderer.next()
  await wait(700)
  check(new Set(sent()).size === sent().length, 'paid twice on a page turn')
  check(calls.every(c => !c.parts.join('').includes('TRANS')), 'recursive translation')
  window.setReadingTranslation({...options, mode:'translation-only'})
  await wait(350)
  check(getComputedStyle(all[0]).fontSize === '0px', 'source still shown')
  window.setReadingTranslation(null)
  check(!doc.querySelector('.translated-text') && all[0].textContent === expected[0] &&
    getComputedStyle(all[0]).fontSize !== '0px', 'original did not survive stop')
  await renderer.goTo({index:0, anchor:1})
  await wait(400)
  calls.length = 0
  window.setReadingTranslation({...options, id:2, context:12000})
  await wait(950)
  check(calls[0].context.includes('Chapter 1') && calls[0].context.length <= 12000, 'bad context')
  check(sent().some(s => s.includes('Chapter 2')), 'missing chapter preview')
  await renderer.nextSection()
  await wait(950)
  check(new Set(sent()).size === sent().length, 'next chapter not cached')
  window.setReadingTranslation(null)
  calls.length = 0
  fail = true
  window.setReadingTranslation({...options,id:3})
  await wait(500)
  await renderer.next()
  await wait(800)
  check(paused === 1 && calls.length === 1, 'failure handling ' + JSON.stringify([paused,calls.length]))
  check(!renderer.getContents()[0].doc.querySelector('.translated-text'), 'rendered failure')
  window.setReadingTranslation(null)
  fail = false
  calls.length = 0
  const huge = '<p>' + 'word '.repeat(12000) + 'END OF CHAPTER</p>'
  book.sections.push({load: () => URL.createObjectURL(new Blob([huge], {type:'text/html'}))})
  await renderer.goTo({index:2})
  await wait(500)
  window.setReadingTranslation({...options, id:4, ahead:0})
  await wait(800)
  const total = sent().join(' ').length
  check(total > 0 && total < 4000 && !sent().join(' ').includes('END OF CHAPTER'),
    'invalid single-page batch ' + JSON.stringify([total, paused, renderer.getTranslationWindow(),
      renderer.getContents()[0].index, renderer.getContents()[0].doc.body.textContent.length,
      renderer.getContents()[0].doc.querySelector('p').getBoundingClientRect()]))
  check(document.querySelector('.translated-text')?.textContent.includes('TRANS'), 'missing range translation')
  window.setReadingTranslation(null)
  check(!document.querySelector('.translated-text'), 'failed to remove range translation')
  renderer.setAttribute('flow', 'scrolled')
  await renderer.goTo({index:0})
  await wait(500)
  calls.length = 0
  window.setReadingTranslation({...options, id:5, ahead:0})
  await wait(900)
  check(sent().length > 0 && sent().length < 20, 'scroll window not bounded')
  window.setReadingTranslation(null)
  let release
  window.flutter_inappwebview.callHandler = () => new Promise(resolve => { release = resolve })
  window.setReadingTranslation({...options, id:6})
  await wait(550)
  check(!!release, 'no pending translation')
  window.setReadingTranslation(null)
  release(['LATE'])
  await wait(50)
  check(!renderer.getContents()[0].doc.querySelector('.translated-text'), 'late result after stop')
  document.getElementById('result').textContent = 'PASS'
}

test('headless Foliate layout, priority, preview cache, next chapter and failure pause',
  {skip: !existsSync(chrome)}, async () => {
    const dir = await mkdtemp(join(tmpdir(), 'anx-read-test-'))
    const server = createServer()
    let browser, timer
    try {
      const paginator = (await load('paginator.js')).replace('export class Paginator', 'class Paginator')
      const js = await load('translator.js')
      const html = '<!doctype html><body><pre id="result">WAIT</pre>' +
        '<script>const report = body => fetch("/result", {method:"POST",body});window.onerror = report</script>' +
        '<script>' + paginator + '</script><script>' + js + '</script>' +
        '<script>(' + exercise.toString() + ')().then(()=>report(document.getElementById("result").textContent),e=>report(e.stack))</script>'
      const result = new Promise((resolve, reject) => {
        timer = setTimeout(() => reject(Error('Browser test timeout')), 35000)
        server.on('result', resolve)
      })
      server.on('request', async (req, res) => {
        if (req.url === '/result') {
          let body = ''
          for await (const chunk of req) body += chunk
          res.end()
          server.emit('result', body)
          return
        }
        res.setHeader('Content-Type', 'text/html; charset=utf-8')
        res.end(req.url === '/' ? html : '')
      })
      await new Promise(resolve => server.listen(0, '127.0.0.1', resolve))
      browser = spawn(chrome, [
        '--headless', '--no-first-run', '--disable-background-networking',
        '--disable-default-apps','--disable-sync','--disable-extensions',
        '--disable-component-update', '--user-data-dir=' + join(dir, 'profile'),
        'http://127.0.0.1:' + server.address().port,
      ], {stdio:'ignore'})
      assert.equal(await result, 'PASS')
    } finally {
      clearTimeout(timer)
      if (browser && browser.exitCode === null) {
        const exited = once(browser, 'exit')
        browser.kill()
        await exited
      }
      server.close()
      await rm(dir, {recursive:true, force:true, maxRetries:3})
    }
  })
