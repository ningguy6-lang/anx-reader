import { browserTest } from './foliate_browser.mjs'

browserTest('horizontal reading starts at the right, scrolls, crosses chapters and keeps the anchor', async () => {
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
  const check = (ok, message) => { if (!ok) throw Error(message) }
  const chapter = name => '<section><title><p>' + name + '</p></title>' +
    Array.from({length: 80}, (_, i) => '<p>第' + i + '段　' +
      '天地玄黄宇宙洪荒日月盈昃辰宿列张'.repeat(3) + '</p>').join('') + '</section>'
  const book = '<?xml version="1.0" encoding="utf-8"?><FictionBook>' +
    '<description><title-info><book-title>卷</book-title><lang>zh</lang></title-info></description>' +
    '<body>' + chapter('上卷') + chapter('下卷') + '</body></FictionBook>'
  const fetchLocal = window.fetch
  window.fetch = (url, init) => url === '/text.fb2' ? Promise.resolve(new Response(book)) : fetchLocal(url, init)
  document.body.style.cssText = 'width:520px;height:410px;margin:0'
  const style = {
    pageTurnStyle: 'horizontalScroll', writingMode: 'horizontal-tb', fontName: 'book',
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
  const view = window.reader.view
  const renderer = view.renderer
  const doc = () => renderer.getContents()[0].doc
  const wheel = options => doc().dispatchEvent(new WheelEvent('wheel', {cancelable:true, ...options}))
  check(renderer.scrolled && renderer.vertical && renderer.writingMode === 'vertical-rl', 'wrong writing mode')
  check(view.lastLocation.chapterLocation.current === 1 && view.lastLocation.chapterLocation.total > 1,
    'incorrect initial page counter')
  check(view.lastLocation.section.current === 0 && renderer.start === 0 && renderer.viewSize > 2000,
    'wrong initial position ' + JSON.stringify([view.lastLocation.section, renderer.start, renderer.viewSize]))
  const paras = doc().querySelectorAll('p')
  check(paras[0].getBoundingClientRect().right > paras[1].getBoundingClientRect().right, 'column order')
  const startCfi = view.lastLocation.cfi
  check(!wheel({deltaY: 127}) && Math.abs(renderer.start - 127) < 1, 'wheel did not scroll by pixels')
  await wait(300)
  check(view.lastLocation.cfi !== startCfi, 'first wheel event did not update progress')
  wheel({deltaX: -103, deltaY: 2})
  check(Math.abs(renderer.start - 230) < 1, 'trackpad did not move left')
  wheel({deltaX: 70})
  check(Math.abs(renderer.start - 160) < 1, 'trackpad did not move back')
  check(wheel({ctrlKey:true, deltaY:100}) && renderer.start === 160, 'pinch was intercepted')
  const key = key => doc().dispatchEvent(new KeyboardEvent('keydown', {key, cancelable:true}))
  key('ArrowLeft')
  await wait(430)
  check(renderer.start > 500, 'left arrow did not advance')
  key('ArrowRight')
  await wait(430)
  check(Math.abs(renderer.start - 160) <= 2, 'right arrow did not return')

  await renderer.goTo({index:0, anchor:1})
  await wait(250)
  wheel({deltaY:100})
  await wait(400)
  check(view.lastLocation.section.current === 1 && renderer.start < 2, 'failed to enter next chapter')
  const lastDoc = doc()
  const target = lastDoc.querySelectorAll('p')[35]
  await renderer.goTo({index:1, anchor: target})
  await wait(300)
  const rightInset = () => renderer.getBoundingClientRect().right
    - lastDoc.defaultView.frameElement.getBoundingClientRect().left
    - target.getBoundingClientRect().right
  const originalInset = rightInset()
  check(renderer.start > 520, 'chapter anchor was not applied')
  for (const mode of ['scroll', 'slide', 'cover', 'curl', 'noAnimation', 'horizontalScroll']) {
    window.changeStyle({pageTurnStyle:mode})
    await wait(330)
    check(doc() === lastDoc, 'mode switch reloaded the chapter')
    const rtl = mode === 'horizontalScroll'
    check(renderer.vertical === rtl && renderer.scrolled === (rtl || mode === 'scroll'), 'incorrect flow: ' + mode)
    const layered = ['slide','cover','curl'].includes(mode)
    check(renderer.getAttribute('page-turn-mode') === (layered ? mode : 'native'), 'incorrect turn layer: ' + mode)
    const {mapRect, origin, size} = renderer.getTranslationWindow()
    const rect = mapRect(target.getBoundingClientRect())
    check(rect.left < origin + size && rect.right >= origin,
      'lost target on ' + mode + ' ' + JSON.stringify([origin, size, rect]))
  }
  // Fonts and line metrics may change the total length. The target paragraph
  // must stay the same distance from the reader's right edge.
  check(Math.abs(rightInset() - originalInset) < 2,
    'position moved after round trip ' + JSON.stringify([originalInset, rightInset()]))
  await renderer.goTo({index:1, anchor:1})
  await renderer.next()
  check(view.lastLocation.section.current === 1, 'went past last chapter')
  await renderer.goTo({index:1, anchor:0})
  wheel({deltaY:-95})
  await wait(400)
  check(view.lastLocation.section.current === 0 && Math.abs(renderer.viewSize - renderer.end) < 2,
    'returning to the preceding chapter did not land at its end')
  // A rightward finger drag at the end of the chapter reveals the next one.
  const touch = (type, screenX) => {
    const event = new Event(type, {cancelable:true})
    const point = {screenX, screenY:200}
    Object.assign(event, {changedTouches:[point], touches:type === 'touchend' ? [] : [point]})
    doc().dispatchEvent(event)
  }
  touch('touchstart', 150)
  touch('touchmove', 245)
  touch('touchend', 245)
  await wait(400)
  check(view.lastLocation.section.current === 1 && renderer.start < 2, 'swipe at chapter edge')
})

browserTest('fixed pages fit height in spine order, retain zoom, navigation and vertical scrolling', async () => {
  await import('./src/fixed-layout.js')
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
  const check = (ok, message) => { if (!ok) throw Error(message) }
  const renderer = document.createElement('foliate-fxl')
  renderer.style.cssText = 'width:500px;height:400px'
  document.body.appendChild(renderer)
  const sections = Array.from({length: 12}, (_, i) => ({
    load: () => URL.createObjectURL(new Blob(['<!doctype html><meta name="viewport" content="width=' +
      (i === 0 ? 1800 : 600) + ',height=800"><body>' + i + '</body>'], {type:'text/html'}))
  }))
  renderer.open({dir:'ltr', sections, rendition:{spread:'both'}})
  renderer.setAttribute('flow', 'scrolled-rtl')
  await renderer.goTo({index:0})
  await wait(400)
  const frame = i => renderer.getContents().find(({doc}) => doc.body.textContent === String(i))
    ?.doc.defaultView.frameElement
  const rect = i => frame(i).getBoundingClientRect()
  const right = renderer.getBoundingClientRect().right
  check(renderer.index === 0 && Math.abs(rect(0).right - right) < 1 && rect(0).height === 400, 'first page')
  check(rect(0).width === 900 && rect(1).right === rect(0).left, 'pages out of order or rotated')
  const wheel = options => frame(0).contentDocument.dispatchEvent(new WheelEvent('wheel', {cancelable:true, ...options}))
  wheel({deltaY:105})
  check(rect(0).right === right + 105, 'wheel should reveal the left part of the page')
  wheel({deltaX:105})
  check(rect(0).right === right, 'return to right edge')
  await renderer.next()
  await wait(650)
  check(Math.abs(rect(0).left - renderer.getBoundingClientRect().left) < 1 && renderer.index === 0,
    'skipped wide page ' + JSON.stringify([renderer.index, rect(0)]))
  await renderer.next()
  await wait(650)
  check(renderer.index === 1 && Math.abs(rect(1).right - right) < 1,
    'page navigation ' + JSON.stringify([renderer.index, rect(1)]))
  renderer.setZoom(1.5)
  check(rect(1).height === 600, 'zoom')
  renderer.setZoom(1)
  await renderer.goTo({index:5})
  await wait(350)
  check(Math.abs(rect(5).right - right) < 1 && renderer.index === 5,
    'direct navigation ' + JSON.stringify([renderer.index, rect(5)]))
  renderer.setAttribute('flow', 'scrolled')
  await wait(400)
  check(renderer.index === 5 && Math.abs(rect(5).top - renderer.getBoundingClientRect().top) < 2 &&
    rect(5).width === 500, 'vertical mode did not restore the same page')
  renderer.setAttribute('flow', 'scrolled-rtl')
  await wait(400)
  check(renderer.index === 5 && Math.abs(rect(5).right - right) < 1,
    'return to horizontal mode ' + JSON.stringify([renderer.index, rect(5), right]))
  await renderer.prev()
  await wait(650)
  check(renderer.index === 4, 'previous page')
  renderer.style.width = '950px'
  await wait(200)
  await renderer.goTo({index:10})
  await wait(350)
  check(renderer.index === 10 && rect(10).left >= renderer.getBoundingClientRect().left,
    'a wide screen lost the selected page near the end of the book')
  await renderer.next()
  await wait(400)
  check(renderer.index === 11, 'final page on a wide screen')
  renderer.destroy()
})

browserTest('the PDF reader opens at the right edge of page one and reports viewport taps', async () => {
  // Small local PDF with four landscape pages and no external fonts or images.
  const objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Count 4 /Kids [3 0 R 4 0 R 5 0 R 6 0 R] >>',
    ...Array(4).fill('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 1200 600] /Resources <<>> >>'),
  ]
  let pdf = '%PDF-1.4\n'
  let xref = 'xref\n0 7\n0000000000 65535 f \n'
  objects.forEach((body, i) => {
    xref += String(pdf.length).padStart(10, '0') + ' 00000 n \n'
    pdf += (i + 1) + ' 0 obj\n' + body + '\nendobj\n'
  })
  pdf += xref + 'trailer\n<< /Root 1 0 R /Size 7 >>\nstartxref\n' + pdf.length + '\n%%EOF'
  const fetchLocal = window.fetch
  window.fetch = (url, init) => url === '/fixture.pdf' ? Promise.resolve(new Response(pdf)) : fetchLocal(url, init)
  document.body.style.cssText = 'width:500px;height:400px;margin:0'
  history.replaceState(null, '', '?' + new URLSearchParams({
    url: JSON.stringify('/fixture.pdf'),
    style: JSON.stringify({pageTurnStyle:'horizontalScroll', writingMode:'auto', maxColumnCount:2}),
    readingRules: JSON.stringify({convertChineseMode:'none'}),
  }))
  let clickX
  const ready = new Promise((resolve, reject) => {
    window.flutter_inappwebview = {callHandler(name, data) {
      if (name === 'onLoadEnd') resolve()
      if (name === 'onClick') clickX = data.x
    }}
    console.error = (...args) => reject(Error(args.join(' ')))
    setTimeout(() => reject(Error('PDF did not load')), 7000)
  })
  await new Promise((resolve, reject) => {
    const script = document.createElement('script')
    script.src = '/src/vendor/pdfjs/pdf.js'
    script.onload = resolve
    script.onerror = reject
    document.head.appendChild(script)
  })
  await import('./src/book.js')
  await ready
  await new Promise(resolve => setTimeout(resolve, 500))
  const renderer = window.reader.view.renderer
  const {doc} = renderer.getContents()[0]
  const rect = doc.defaultView.frameElement.getBoundingClientRect()
  if (renderer.index !== 0 || Math.abs(rect.right - 500) > 1 || rect.width < 795)
    throw Error('PDF start ' + JSON.stringify([renderer.index, rect]))
  doc.dispatchEvent(new MouseEvent('click', {clientX:(100 - rect.left) / doc.scale, clientY:40}))
  if (!(Math.abs(clickX * window.innerWidth - 100) < 2))
    throw Error('incorrect tap position ' + clickX)
})
