import { readFileSync } from 'node:fs'
import { browserTest } from './foliate_browser.mjs'

browserTest('TTS reads successive short sections once, skips empty sections and stops at EOF', async () => {
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
  const check = (ok, message) => { if (!ok) throw Error(message) }
  const chapter = text => '<section><p>' + text + '</p></section>'
  const book = '<?xml version="1.0" encoding="utf-8"?><FictionBook>' +
    '<description><title-info><book-title>卷</book-title><lang>zh</lang></title-info></description>' +
    '<body>' + ['甲。乙。', '丙。', '　', '丁。丁。', '戊。'].map(chapter).join('') + '</body></FictionBook>'
  const fetchLocal = window.fetch
  window.fetch = (url, init) => url === '/text.fb2' ? Promise.resolve(new Response(book)) : fetchLocal(url, init)
  document.body.style.cssText = 'width:520px;height:410px;margin:0'
  const style = {
    pageTurnStyle: 'slide', writingMode: 'horizontal-tb', fontName: 'book',
    fontSize: 1, spacing: 1.5, columnThreshold: 720, sideMargin: 4, topMargin: 10,
    bottomMargin: 10, maxColumnCount: 1, backgroundImage: 'none', useBookStyles: true
  }
  history.replaceState(null, '', '?' + new URLSearchParams({
    url: JSON.stringify('/text.fb2'), style: JSON.stringify(style),
    readingRules: JSON.stringify({convertChineseMode: 'none'}),
  }))
  const ready = new Promise((resolve, reject) => {
    window.flutter_inappwebview = {callHandler(name) { if (name === 'onLoadEnd') resolve() }}
    console.error = (...args) => reject(Error(args.join(' ')))
    setTimeout(() => reject(Error('Reader failed to load')), 5000)
  })
  await import('./src/book.js')
  await ready
  await wait(350)

  const index = () => reader.view.renderer.getContents()[0].index
  check(ttsHere()?.trim() === '甲。', 'first sentence')
  const local = await ttsReadAhead(false)
  check(local.complete && local.sentences.length === 1 &&
    local.sentences[0].text.trim() === '乙。', 'disabled autoplay prefetched a chapter')
  const ahead = await ttsReadAhead(true)
  check(ahead.complete && ahead.sentences.map(s => s.text.trim()).join('') === '乙。丙。丁。丁。戊。',
    'wrong buffered text ' + JSON.stringify(ahead))
  check(ahead.sentences.map(s => +!!s.startsSection).join('') === '01101', 'wrong preview boundaries')
  check(index() === 0 && ttsCurrentDetail().text.trim() === '甲。', 'prefetch moved the reader')
  check(ttsPrepare()?.trim() === '乙。', 'preview lost the second sentence')
  check((await ttsNext(false)).trim() === '乙。', 'advance within the same section')
  check(!ttsPrepare() && !await ttsNext(false) && index() === 0, 'off must stay put')
  const heard = []
  for (let i = 0; i < 10; i++) {
    const text = await ttsNext(true)
    if (!text) break
    heard.push(text.trim())
  }
  check(heard.join('') === '丙。丁。丁。戊。', 'wrong narration ' + JSON.stringify(heard))
  check(!await ttsNext(true), 'replayed last section')
  check((await ttsPrevSection()).trim() === '丁。', 'manual previous')
  check((await ttsNextSection()).trim() === '戊。', 'manual next')
  check(await ttsRestorePosition(ahead.sentences[2].cfi), 'could not restore the first duplicate')
  check(ttsCurrentDetail().cfi === ahead.sentences[2].cfi, 'first duplicate has the wrong position')
  check((await ttsNext(false)).trim() === '丁。', 'missed the second duplicate')
  check(ttsCurrentDetail().cfi === ahead.sentences[3].cfi &&
    ttsCurrentDetail().cfi !== ahead.sentences[2].cfi, 'identical lines share a speaker correction')
  check(await ttsRestorePosition(ahead.sentences[3].cfi), 'could not restore the second duplicate')
  check((await ttsNext(true)).trim() === '戊。', 'replayed a duplicate after restore')
  const renderer = reader.view.renderer
  renderer.nextSection = undefined
  check(!await ttsNext(true), 'no chapter navigation')
})

if (process.env.ANX_TEST_CONVERT_EPUB === '1') {
  const data = readFileSync(new URL('../.fvm/conversion-test.epub', import.meta.url), 'base64')
  browserTest('EPUB narration crosses from inline text and images to the next heading and table', async ({ data }) => {
    const epub = Uint8Array.from(atob(data), c => c.charCodeAt(0))
    const local = window.fetch
    window.fetch = (url, init) => url === '/book.epub' ? Promise.resolve(new Response(epub)) : local(url, init)
    document.body.style.cssText = 'width:490px;height:420px;margin:0'
    history.replaceState(null, '', '?' + new URLSearchParams({
      url: JSON.stringify('/book.epub'),
      style: JSON.stringify({ pageTurnStyle: 'noAnimation', writingMode: 'auto', fontSize: 1, maxColumnCount: 1 }),
      readingRules: JSON.stringify({ convertChineseMode: 'none' }),
    }))
    const ready = new Promise(resolve => {
      window.flutter_inappwebview = { callHandler(name) { if (name === 'onLoadEnd') resolve() } }
    })
    await import('./src/book.js')
    await ready
    await new Promise(resolve => setTimeout(resolve, 250))
    ttsHere()
    const ahead = await ttsReadAhead(true)
    if (ahead.sentences.map(s => s.text.trim()).join('|') !== '测试重排 inline|链接|下一章|唯一末段') {
      throw Error('Wrong EPUB buffer ' + JSON.stringify(ahead))
    }
    const heard = []
    for (let text = ttsHere(); text && heard.length < 12; text = await ttsNext(true)) {
      heard.push(text.trim())
    }
    if (heard.join('|') !== '第一章 & 示例|测试重排 inline|链接|下一章|唯一末段') {
      throw Error('Unexpected EPUB narration ' + JSON.stringify(heard))
    }
    if (await ttsNext(true)) throw Error('EPUB restarted')
    if (!await ttsRestorePosition(ahead.sentences[1].cfi) || (await ttsNext(true)).trim() !== '下一章') {
      throw Error('Wrong EPUB position after restoring playback')
    }
  }, { data })
}
