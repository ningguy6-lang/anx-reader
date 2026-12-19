import {readFileSync} from 'node:fs'
import {browserTest} from './foliate_browser.mjs'

// ANX_READING_FIXTURES=1 flutter test test/reading_session_test.dart creates
// two same-title EPUBs. Never use the user's library in the browser runner.
if (process.env.ANX_READING_FIXTURES==='1') for (const edition of ['a','b']) {
  const data=readFileSync(new URL(`../.fvm/edition-${edition}.epub`,import.meta.url),'base64')
  browserTest('source EPUB '+edition+' read order, clean selection, font change and CFI return',async({edition,data})=>{
    const assert=(ok,reason)=>{if(!ok)throw Error(reason)}
    const wait=ms=>new Promise(resolve=>setTimeout(resolve,ms))
    const epub=Uint8Array.from(atob(data),c=>c.charCodeAt(0))
    const local=window.fetch
    window.fetch=(url,options)=>url==='/test.epub'?Promise.resolve(new Response(epub)):local(url,options)
    document.body.style.cssText='width:490px;height:420px;margin:0'
    const style={pageTurnStyle:'noAnimation',writingMode:'horizontal-tb',fontName:'book',fontSize:1,spacing:1.5,columnThreshold:720,sideMargin:4,topMargin:10,bottomMargin:10,maxColumnCount:1,backgroundImage:'none',useBookStyles:true}
    history.replaceState(null,'','?'+new URLSearchParams({
      url:JSON.stringify('/test.epub'),style:JSON.stringify(style),readingRules:JSON.stringify({convertChineseMode:'none'})
    }))
    const events=[]
    window.flutter_inappwebview={callHandler(name,data){events.push({name,data})}}
    await import('./src/source-reader.js')
    await import('./src/book.js')
    for(let i=0;i<100&&!events.some(e=>e.name==='onLoadEnd');i++)await wait(60)
    await wait(260)
    const view=window.reader.view
    const {read}=window.anxSource
    const order=await read({kind:'order'})
    assert(order.current===0 && order.sections.map(s=>s.index).join()==='0,1','order '+JSON.stringify(order))
    const {doc}=view.renderer.getContents()[0]
    const p=doc.querySelector('p')
    const translation=doc.createElement('span')
    translation.className='translated-text'
    translation.textContent='LEAKED_TRANSLATION'
    p.append(translation)
    const range=doc.createRange()
    range.selectNodeContents(translation)
    assert(window.anxSource.includesTranslation(range),'translation treated as quote')
    assert(!window.theChapterContent().includes('LEAKED'),'chapter contaminated')
    const raw=await read({kind:'current'})
    assert(!raw.reason && !raw.text.includes('LEAKED') && raw.text.includes(edition==='a'?'甲版':'乙版'),JSON.stringify(raw))
    const focus = await read({kind:'quote',cfi:raw.cfi,needle:p.firstChild.data})
    assert(focus.text===p.firstChild.data && focus.start===6,'bad exact locator')
    range.selectNodeContents(p.firstChild)
    const cfi=view.getCFI(0,range)
    assert(cfi===focus.cfi,'quote not anchored at selected text')
    const q=await read({kind:'quote',cfi})
    assert(q.text===p.firstChild.data && q.index===0,JSON.stringify(q))
    await view.goTo(1)
    await wait(200)
    window.changeStyle({...style,fontSize:2})
    await wait(300)
    const checked=await read({kind:'quote',cfi})
    assert(checked.text===q.text && checked.start===q.start,'font change broke locator')
    await view.goTo(cfi)
    await wait(280)
    const target=await view.resolveCFI(cfi)
    const visible=view.renderer.getContents().find(d=>d.index===0)
    assert(visible && target.anchor(visible.doc).toString()===q.text,'wrong returned passage')
    const ranges=[]
    for(const {index} of order.sections) {
      const r=await read({index})
      const check=await read({kind:'quote',cfi:r.cfi})
      assert(check.text===r.text && check.start===r.start && check.end===r.end,'unresolvable section')
      ranges.push(r)
    }
    await fetch('/ledger',{method:'POST',body:JSON.stringify({fixture:edition,q,order,ranges})})
  },{edition,data})
  browserTest('import session '+edition+' returns one metadata event',async({data})=>{
    const epub=Uint8Array.from(atob(data),c=>c.charCodeAt(0))
    const local=window.fetch
    window.fetch=(url,options)=>url==='/import.epub'?Promise.resolve(new Response(epub)):local(url,options)
    history.replaceState(null,'','?'+new URLSearchParams({
      url:JSON.stringify('/import.epub'), importing:'true',style:'{}',readingRules:'{}'
    }))
    const events=[]
    window.flutter_inappwebview={callHandler(name,data){events.push({name,data})}}
    await import('./src/book.js')
    for(let i=0;i<90 && !events.length;i++)await new Promise(resolve=>setTimeout(resolve,40))
    await new Promise(resolve=>setTimeout(resolve,120))
    const results=events.filter(e=>e.name==='onMetadata')
    if(results.length!==1||results[0].data.title!=='同题' || events.some(e=>e.name==='onLoadEnd'))
      throw Error('wrong import result '+JSON.stringify(events.map(e=>[e.name,e.data?.title])))
  },{data})
}
