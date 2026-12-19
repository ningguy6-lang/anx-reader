import { readFileSync } from 'node:fs'
import { browserTest } from './foliate_browser.mjs'

// Generate the synthetic book first with
// ANX_TEST_CONVERT_EPUB=1 flutter test test/pdf_conversion_test.dart
if (process.env.ANX_TEST_CONVERT_EPUB === '1') {
  const base64 = readFileSync(new URL('../.fvm/conversion-test.epub',import.meta.url), 'base64')
  browserTest('converted EPUB loads with a working TOC, rich text, image and searchable second chapter', async ({base64})=>{
    const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
    const check = (ok, message) => { if (!ok) throw Error(message) }
    const epub = Uint8Array.from(atob(base64), char => char.charCodeAt(0))
    const local = window.fetch
    window.fetch = (url, options) => url === '/sample.epub'
      ? Promise.resolve(new Response(epub, {headers:{'Content-Type':'application/epub+zip'}}))
      : local(url, options)
    history.replaceState(null,'','?'+new URLSearchParams({
      url:JSON.stringify('/sample.epub'),searchOnly:'1',
      style:JSON.stringify({pageTurnStyle:'noAnimation',writingMode:'auto',maxColumnCount:1}),
      readingRules:JSON.stringify({convertChineseMode:'none'}),
    }))
    window.flutter_inappwebview = {callHandler() {}}
    await import('./src/book.js')
    for (let i=0; i<120 && !window.bookSearchReady; i++) await wait(75)
    check(window.bookSearchReady,'reader failed to load EPUB')
    const book = window.reader.view.book
    check(book.sections.length===2 && book.toc[1]?.label==='下一章','unexpected TOC '+JSON.stringify(book.toc))
    const first = await book.sections[0].createDocument()
    check(first.querySelector('strong')?.textContent==='重排','missing bold text')
    check(first.querySelectorAll('img').length===1,'unexpected image count')
    const second = await book.sections[1].createDocument()
    check(second.querySelector('td')?.textContent==='唯一末段','table cell missing')
    await window.search('唯一末段',{id:'epub-test',visible:false})
    const result=JSON.parse(window.readBookSearch('epub-test',0))
    check(result.done && result.coverage.hits===1 && result.coverage.total===2,JSON.stringify(result))
    window.releaseBookSearch('epub-test')
  },{base64})
}
