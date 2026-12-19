import {browserTest} from './foliate_browser.mjs'

for (const headless of [true,false]) {
  browserTest((headless ? 'headless' : 'visible') + ' PDF text, CMap, image, last-page hit, limits and CFI', async ({headless}) => {
    const wait = ms => new Promise(resolve => setTimeout(resolve,ms))
    const check = (test, msg) => { if (!test) throw Error(msg) }
    const stream = (str, extra = '') => '<< ' + extra + ' /Length ' + str.length + ' >>\nstream\n' + str + '\nendstream'
    const objects = [
      '<< /Type /Catalog /Pages 2 0 R /Outlines 15 0 R >>',
      '<< /Type /Pages /Count 4 /Kids [3 0 R 4 0 R 5 0 R 6 0 R] >>',
      ...[7,8,9,10].map(i => '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] /Resources << /Font << /A 11 0 R /B 12 0 R >> /XObject << /I 14 0 R >> >> /Contents '+i+' 0 R >>'),
      stream('BT /A 12 Tf 20 500 Td (ordinary marker marker) Tj ET'),
      stream('BT /B 16 Tf 20 500 Td <4E2D6587> Tj ET'),
      stream('q 100 0 0 100 10 10 cm /I Do Q'),
      stream('BT /A 12 Tf 20 500 Td (marker LASTUNIQUE) Tj ET'),
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
      '<< /Type /Font /Subtype /Type0 /BaseFont /STSong-Light /Encoding /UniGB-UCS2-H /DescendantFonts [13 0 R] >>',
      '<< /Type /Font /Subtype /CIDFontType0 /BaseFont /STSong-Light /FontDescriptor 17 0 R /CIDSystemInfo << /Registry (Adobe) /Ordering (GB1) /Supplement 4 >> >>',
      stream('ff0000>', '/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode'),
      '<< /Type /Outlines /First 16 0 R /Last 16 0 R /Count 1 >>',
      '<< /Title (Last chapter) /Parent 15 0 R /Dest [6 0 R /Fit] >>',
      '<< /Type /FontDescriptor /FontName /STSong-Light /Flags 6 /FontBBox [0 -211 1000 900] /ItalicAngle 0 /Ascent 880 /Descent -120 /CapHeight 700 /StemV 80 >>',
    ]
    let pdf = '%PDF-1.4\n'
    const count = objects.length+1
    let xref = 'xref\n0 '+count+'\n0000000000 65535 f \n'
    objects.forEach((body,i) => {
      xref += String(pdf.length).padStart(10,'0')+' 00000 n \n'
      pdf += (i+1)+' 0 obj\n'+body+'\nendobj\n'
    })
    pdf += xref+'trailer\n<< /Root 1 0 R /Size '+count+' >>\nstartxref\n'+pdf.length+'\n%%EOF'
    const local = window.fetch
    window.fetch = (url, init) => url === '/sample.pdf' ? Promise.resolve(new Response(pdf)) : local(url,init)
    document.body.style.cssText = 'width:520px;height:510px;margin:0'
    history.replaceState(null, '', '?' + new URLSearchParams({
      url:JSON.stringify('/sample.pdf'), searchOnly: headless ? '1':'0',
      style: JSON.stringify({pageTurnStyle:'noAnimation',writingMode:'auto',maxColumnCount:1}),
      readingRules: JSON.stringify({convertChineseMode:'none'}),
    }))
    let ready = false
    window.flutter_inappwebview = {callHandler(name) { if(name==='onLoadEnd') ready=true }}
    await new Promise((resolve,reject)=>{
      const script = document.createElement('script')
      script.src='/src/vendor/pdfjs/pdf.js'
      script.onload=resolve
      script.onerror=reject
      document.head.appendChild(script)
    })
    await import('./src/source-reader.js')
  await import('./src/book.js')
    for (let i=0; i<120 && !(ready||window.bookSearchReady); i++) await wait(75)
    check(headless ? window.bookSearchReady : ready,'not ready '+window.bookSearchFailed)
    const view = window.reader.view
    const run = async (query,opts={})=>{
      const id = query
      const pending = window.search(query,{id,visible:!headless,...opts})
      const initial = JSON.parse(window.readBookSearch(id,0))
      check(!initial.done,'premature done')
      await pending
      const result = JSON.parse(window.readBookSearch(id,0))
      check(result.done && !result.error,JSON.stringify(result))
      await fetch('/ledger',{method:'POST',body:JSON.stringify({query,...result.coverage})})
      window.releaseBookSearch(id)
      return result
    }
    const last = await run('LASTUNIQUE')
    check(last.coverage.total===4 && last.coverage.text===3 && last.coverage.empty.join()==='3' && last.coverage.failed.length===0,JSON.stringify(last))
    const hit = last.results[0]
    check(hit?.label==='Last chapter' && hit.index===3 && hit.subitems[0].excerpt.match==='LASTUNIQUE',JSON.stringify(last))
    const read=window.anxSource.read
    const order=await read({kind:'order'})
    check(order.sections.length===4,'source order')
    if(headless){
      const ranges=[]
      for(const {index} of order.sections){
        const r=await read({index})
        if(!r.reason)check((await read({kind:'quote',cfi:r.cfi})).text===r.text,'bad PDF return')
        ranges.push(r)
      }
      await fetch('/ledger',{method:'POST',body:JSON.stringify({fixture:'mixed',pdf,order,ranges})})
    }
    const first=await read({index:0})
    check((await read({kind:'quote',cfi:first.cfi,needle:'marker'})).reason==='ambiguous','ambiguous quote guessed')
    const scan=await read({index:2})
    check(scan.page===3 && scan.reason==='noTextLayer',JSON.stringify(scan))
    const quote=await read({kind:'quote',cfi:hit.subitems[0].cfi})
    check(quote.text==='LASTUNIQUE' && quote.page===4,JSON.stringify(quote))
    const part=await read({index:0,limit:6})
    check(part.reason==='truncated' && part.end===6 && (await read({kind:'quote',cfi:part.cfi})).text===part.text,JSON.stringify(part))
    const target = await view.resolveNavigation(hit.subitems[0].cfi)
    check(target.index===3,'wrong CFI page')
    check(target.anchor(await view.book.sections[3].createDocument()).toString()==='LASTUNIQUE','range mismatch')
    if(!headless) {
      const href = view.book.toc[0].href
      await window.goToHref(href)
      await wait(450)
      const page = view.renderer.getContents().find(p=>p.index===3)
      check(page && target.anchor(page.doc).toString()==='LASTUNIQUE','toc or visible range mismatch')
      await view.goTo(0)
      await window.goToCfi(hit.cfi)
      await wait(400)
      check(view.renderer.getContents().some(p=>p.index===3),'CFI navigation failed')
    }
    check((await run('中文')).results[0]?.index===1,'CMap '+(await view.book.sections[1].createDocument()).body.innerHTML)
    const small = await run('marker',{maxResults:1,maxSnippets:1})
    check(small.coverage.truncated && small.coverage.hits===1,'truncated results counted as exhaustive')
    const third = await run('ordinary',{visible:false})
    check(third.results.length===1,'live AI affected by visible search')
    const original = view.book.sections[0].createDocument
    view.book.sections[0].createDocument = async ()=>{ throw Error('isolated page fault') }
    const partial = await run('LASTUNIQUE')
    check(partial.coverage.failed.join()==='1' && partial.coverage.hits===1,'page failure swallowed')
    view.book.sections[0].createDocument = original
  }, {headless})
}

browserTest('cross-node anchors, selection, same-range reselection and existing highlight click', async ()=>{
  const wait = ms=>new Promise(resolve=>setTimeout(resolve,ms))
  const book = '<?xml version="1.0" encoding="utf-8"?><FictionBook><description><title-info><book-title>Example</book-title><lang>en</lang></title-info></description>' +
    '<body><section><title><p>One</p></title><p>left<strong>middle</strong>right</p><p>extra</p></section></body></FictionBook>'
  const fetchLocal=window.fetch
  window.fetch=(url,init)=>url==='/fixture.fb2'?Promise.resolve(new Response(book)):fetchLocal(url,init)
  document.body.style.cssText='width:500px;height:410px;margin:0'
  history.replaceState(null,'','?'+new URLSearchParams({
    url:JSON.stringify('/fixture.fb2'),
    style:JSON.stringify({pageTurnStyle:'noAnimation',writingMode:'horizontal-tb',fontName:'book',fontSize:1,spacing:1.5,columnThreshold:720,sideMargin:4,topMargin:10,bottomMargin:10,maxColumnCount:1,backgroundImage:'none',useBookStyles:true}),
    readingRules:JSON.stringify({convertChineseMode:'none'}),
  }))
  const events=[]
  const ready=new Promise((resolve,reject)=>{
    window.flutter_inappwebview={callHandler(name,data){events.push({name,data});if(name==='onLoadEnd')resolve()}}
    setTimeout(()=>reject(Error('load timeout')),5000)
  })
  await import('./src/source-reader.js')
  await import('./src/book.js')
  await ready
  await wait(350)
  const check=(ok,msg)=>{if(!ok)throw Error(msg)}
  const view=window.reader.view
  for(const matchDiacritics of [true,false]){
    await window.search('leftmiddleright',{visible:false,id:'range',matchDiacritics})
    const report=JSON.parse(window.readBookSearch('range',0))
    const item=report?.results[0]?.subitems[0]
    check(item?.excerpt.match==='leftmiddleright',JSON.stringify(report))
    const {index,anchor}=await view.resolveNavigation(item.cfi)
    check(anchor(await view.book.sections[index].createDocument()).toString()==='leftmiddleright','anchor')
    window.releaseBookSearch('range')
  }
  const {doc} = view.renderer.getContents()[0]
  const paragraph=Array.from(doc.querySelectorAll('p')).find(p=>p.textContent==='leftmiddleright')
  const range=doc.createRange()
  range.setStart(paragraph.firstChild,0)
  range.setEnd(paragraph.lastChild,5)
  const gesture=async ()=>{
    const selection=doc.getSelection()
    selection.removeAllRanges()
    await wait(50)
    doc.dispatchEvent(new PointerEvent('pointerdown',{pointerType:'mouse'}))
    selection.addRange(range.cloneRange())
    await wait(50)
    doc.dispatchEvent(new PointerEvent('pointerup',{pointerType:'mouse'}))
    await wait(75)
  }
  await gesture()
  const target=events.find(e=>e.name==='onSelectionEnd')?.data
  check(target?.text==='leftmiddleright','selection '+events.map(e=>e.name))
  window.addAnnotation({id:42,value:target.cfi,note:target.text,type:'highlight',color:'#ffff00'})
  await wait(100)
  await gesture()
  const selections=events.filter(e=>e.name==='onSelectionEnd')
  check(selections.length===2 && selections[1].data.cfi===target.cfi,'reselection')
  doc.getSelection().removeAllRanges()
  await wait(90)
  const rect=range.getClientRects()[0]
  paragraph.dispatchEvent(new MouseEvent('click',{clientX:rect.left+4,clientY:rect.top+5,bubbles:true,cancelable:true}))
  await wait(100)
  check(events.some(e=>e.name==='onAnnotationClick' && e.data.annotation.id===42),'highlight click '+events.map(e=>e.name))
  const pending = window.search('left',{visible:true,id:'stale'})
  window.clearSearch()
  await pending
  check(window.readBookSearch('stale',0)===null,'cleared search came back')
})
