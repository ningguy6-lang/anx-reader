import {readFileSync} from 'node:fs'
import {browserTest} from './foliate_browser.mjs'

// ANX_READING_FIXTURES=1 flutter test test/reading_session_test.dart creates
// two same-title EPUBs. Never use the user's library in the browser runner.
if (process.env.ANX_READING_FIXTURES==='1') for (const edition of ['a']) {
  const data=readFileSync(new URL(`../.fvm/edition-${edition}.epub`,import.meta.url),'base64')
  browserTest('source EPUB '+edition+' margin and font tests',async({edition,data})=>{
    const assert=(ok,reason)=>{if(!ok)throw Error(reason)}
    const wait=ms=>new Promise(resolve=>setTimeout(resolve,ms))
    const epub=Uint8Array.from(atob(data),c=>c.charCodeAt(0))
    const local=window.fetch
    window.fetch=(url,options)=>url==='/test.epub'?Promise.resolve(new Response(epub)):local(url,options)
    document.body.style.cssText='width:490px;height:420px;margin:0'
    const style={pageTurnStyle:'scroll',writingMode:'horizontal-tb',fontName:'book',fontSize:1,spacing:1.5,columnThreshold:720,sideMargin:4,topMargin:90,bottomMargin:50,maxColumnCount:1,backgroundImage:'none',useBookStyles:false,fontColor:'#343434',backgroundColor:'#fbfbf3',paragraphSpacing:0,letterSpacing:0,textIndent:0}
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
    const measures=[]
    for (const s of [style,{...style,spacing:0,fontSize:0.5},{...style,topMargin:0,bottomMargin:0}]) {
      window.changeStyle(s)
      await wait(360)
      const {doc}=view.renderer.getContents()[0]
      const para = doc.querySelector("p")
      const computed=doc.defaultView.getComputedStyle(para)
      const r=doc.defaultView.frameElement.getBoundingClientRect()
      const root = doc.defaultView.frameElement.getRootNode().getElementById('container')
      const rr=root.getBoundingClientRect(), host=view.renderer.getBoundingClientRect()
      measures.push({top:rr.top-host.top,bottom:host.bottom-rr.bottom, frameY:r.top-host.top,fontSize:computed.fontSize,lineHeight:computed.lineHeight,topInner:doc.defaultView.frameElement.parentElement.style.paddingTop,bottomInner:doc.defaultView.frameElement.parentElement.style.paddingBottom})
    }
    const luminance = rgb => rgb.map(n=>n/255)
      .map(n => n<=0.04045 ? n/12.92 : ((n+0.055)/1.055)**2.4)
      .reduce((sum,n,i)=>sum+n*[0.2126,0.7152,0.0722][i],0)
    const contrast=[]
    for (const bg of ['040404','484848','828282','dadada','fbfbf3']) {
      window.changeStyle({...style,backgroundColor:'#'+bg})
      await wait(180)
      const {doc}=view.renderer.getContents()[0]
      const link=doc.createElementNS('http://www.w3.org/1999/xhtml','a')
      link.setAttribute('href','#test')
      link.textContent='Link'
      doc.querySelector('p').append(link)
      const css=doc.defaultView.getComputedStyle(link)
      const a=luminance(bg.match(/../g).map(n=>parseInt(n,16)))
      const b=luminance(css.color.match(/\d+/g).slice(0,3).map(Number))
      const ratio=(Math.max(a,b)+0.05)/(Math.min(a,b)+0.05)
      contrast.push({bg,color:css.color,ratio})
      assert(css.textDecorationLine.includes('underline'),'no link underline')
      assert(ratio>=4.5, 'contrast '+bg+' '+css.color+' '+ratio)
      link.remove()
    }
    await fetch('/ledger',{method:'POST',body:JSON.stringify({measures,contrast})})
    assert(measures[0].top === 90 && measures[0].bottom === 50 && measures[0].frameY === 90,'duplicate margins')
    assert(measures[2].frameY === 0,'zero margin')
    assert(parseFloat(measures[1].lineHeight) >= parseFloat(measures[1].fontSize)*1.14,'collapsed text')
  },{edition,data})
}

browserTest('PDF pinch and blob', async () => {
  // Local PDF with a hundred landscape pages and no external fonts or images.
  const objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    `<< /Type /Pages /Count 100 /Kids [${Array.from({length:100},(_,i)=>`${i+3} 0 R`).join(' ')}] >>`,
    ...Array(100).fill('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 1200 600] /Resources <<>> >>'),
  ]
  let pdf = '%PDF-1.4\n'
  let xref = 'xref\n0 103\n0000000000 65535 f \n'
  objects.forEach((body, i) => {
    xref += String(pdf.length).padStart(10, '0') + ' 00000 n \n'
    pdf += (i + 1) + ' 0 obj\n' + body + '\nendobj\n'
  })
  pdf += xref + 'trailer\n<< /Root 1 0 R /Size 103 >>\nstartxref\n' + pdf.length + '\n%%EOF'
  let maxPixels=0
  const original=HTMLCanvasElement.prototype.toBlob
  HTMLCanvasElement.prototype.toBlob=function(...args){
    maxPixels=Math.max(maxPixels,this.width*this.height)
    return original.apply(this,args)
  }
  const created = new Map(), origCreate = URL.createObjectURL.bind(URL), origRevoke = URL.revokeObjectURL.bind(URL)
  URL.createObjectURL = blob => {const u=origCreate(blob); created.set(u,blob.type); return u}
  URL.revokeObjectURL = url => {created.delete(url);origRevoke(url)}
  // Insert padding before the xref so PDF.js must fetch the end of the file.
  const offset=pdf.indexOf('xref')
  const padding='%'+'.'.repeat(3*1024*1024)+'\n'
  pdf=(pdf.slice(0,offset)+padding+pdf.slice(offset)).replace(/startxref\n\d+/, 'startxref\n'+(offset+padding.length))
  const ranges=[]
  const fetchLocal=window.fetch
  window.fetch=async (url,init)=>{
    const target=new URL(url.url || url,location.origin)
    if(target.pathname!=='/book/sample.pdf')return fetchLocal(url,init)
    const headers=new Headers(init?.headers ?? url.headers)
    const range=headers.get('Range')
    const part=range?.match(/bytes=(\d+)-(\d+)/)
    const start=part?Number(part[1]):0,end=part?Math.min(pdf.length,+part[2]+1):pdf.length
    if(part)ranges.push([start,end])
    const result=new Response(pdf.slice(start,end),{status:part?206:200,headers:{
      'accept-ranges':'bytes','content-length':String(end-start),'content-type':'application/pdf',
      ...(part?{'content-range':`bytes ${start}-${end-1}/${pdf.length}`}:{}),
    }})
    if(!part)result.blob=()=>{throw Error('whole PDF materialized')}
    return result
  }
  document.body.style.cssText = 'width:500px;height:400px;margin:0'
  history.replaceState(null, '', '?' + new URLSearchParams({
    url: JSON.stringify('/book/sample.pdf'),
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
  if(!ranges.length || !ranges.some(([,end])=>end===pdf.length))throw Error('missing PDF tail range')
  const renderer = window.reader.view.renderer
  const {doc} = renderer.getContents()[0]
  const emit = (type,distance)=>{
    const event = new Event(type,{cancelable:true})
    Object.defineProperty(event,'touches',{value:[{clientX:0,clientY:10},{clientX:distance,clientY:10}]})
    doc.dispatchEvent(event)
  }
  const before=renderer.zoom
  emit('touchstart',100)
  emit('touchmove',160)
  emit('touchend',0)
  const after=renderer.zoom
  const modes=[]
  for(const mode of ['scrolled','paginated']){
    renderer.setAttribute('flow',mode)
    await new Promise(resolve=>setTimeout(resolve,480))
    const zoomStart=renderer.zoom
    const doc2=renderer.getContents()[0].doc
    for(const [type,distance] of [['touchstart',100],['touchmove',160],['touchend',0]]){
      const event = new Event(type,{cancelable:true})
      Object.defineProperty(event,'touches',{value:[{clientX:0,clientY:10},{clientX:distance,clientY:10}]})
      doc2.dispatchEvent(event)
    }
    modes.push({mode,zoomStart,end:renderer.zoom})
  }
  for(const section of window.reader.view.book.sections) {
    const pair = await Promise.all([section.load(),section.load()])
    if(pair[0]!==pair[1])throw Error('duplicate rendering')
  }
  await new Promise(resolve=>setTimeout(resolve,300))
  const count=()=>['image/png','text/html'].map(type=>Array.from(created.values()).filter(v=>v===type).length)
  const loaded=count()
  window.reader.view.close()
  await new Promise(resolve=>setTimeout(resolve,300))
  await fetch('/ledger',{method:'POST',body:JSON.stringify({before,after,modes,loaded,maxPixels,ranges,closed:count()})})
  if(after <= before || modes.some(m=>m.end <= m.zoomStart))throw Error('pinch did not zoom')
  if(!maxPixels || maxPixels>4000000)throw Error('oversized canvas')
  if(count().some(Boolean) || loaded.some(n=>n>8))throw Error('PDF resource leak')
})
