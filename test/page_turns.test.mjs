import { browserTest } from './foliate_browser.mjs'

browserTest('unanimated swipes snap once, cancel safely, and leave selections alone', async () => {
  await import('./src/paginator.js')
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
  const renderer = document.createElement('foliate-paginator')
  renderer.style.cssText = 'display:block;width:520px;height:410px'
  document.body.appendChild(renderer)
  renderer.setAttribute('flow', 'paginated')
  renderer.setAttribute('gap', '5%')
  renderer.setAttribute('top-margin', '10px')
  renderer.setAttribute('bottom-margin', '10px')
  renderer.setAttribute('max-column-count', 1)
  renderer.setAttribute('column-threshold', '720px')
  const html = '<!doctype html>' + '<p>Text for a long chapter with several pages.</p>'.repeat(80)
  const url = URL.createObjectURL(new Blob([html], {type:'text/html'}))
  renderer.open({dir:'ltr', sections:[{load: () => url}]})
  await renderer.goTo({index:0})
  await wait(320)
  const doc = renderer.getContents()[0].doc
  const touch = (type, screenX) => {
    const e = new Event('touch' + type, {cancelable:true, bubbles:true})
    const point = {screenX, screenY:170}
    Object.assign(e, {changedTouches:[point], touches:['end','cancel'].includes(type) ? [] : [point]})
    doc.body.dispatchEvent(e)
    return e.defaultPrevented
  }
  const assertPage = page => {
    if (renderer.page !== page || Math.abs(renderer.start - page * renderer.size) > 1)
      throw Error('Expected page ' + page + ', got ' + renderer.start + '/' + renderer.size)
  }
  const first = renderer.page
  if (renderer.pages < 5 || renderer.hasAttribute('animated')) throw Error('invalid fixture: ' + [renderer.pages, renderer.size, renderer.hasAttribute('animated')])
  touch('start', 450)
  if (!touch('move', 40)) throw Error('momentum was not suppressed')
  touch('end', 40)
  await wait(230)
  assertPage(first + 1)
  touch('start', 440)
  touch('move', 135)
  touch('cancel', 135)
  await wait(180)
  assertPage(first + 1)
  const selected = doc.querySelectorAll('p')[12]
  doc.getSelection().selectAllChildren(selected)
  touch('start', 440)
  if (touch('move', 135)) throw Error('selection drag was intercepted')
  touch('end', 135)
  await wait(160)
  assertPage(first + 1)
  if (doc.getSelection().toString() !== selected.textContent) throw Error('selection lost')
  URL.revokeObjectURL(url)
})

browserTest('page snapshots retain XHTML and HTML typography and clean up shadows', async () => {
  const frame = document.createElement('iframe')
  frame.src = '/test/page-turn-rendering.html'
  frame.style.cssText = 'width:740px;height:480px;border:0'
  document.body.appendChild(frame)
  for (let i = 0; i < 300; i++) {
    const result = frame.contentDocument?.getElementById('result')
    if (result?.dataset.status === 'pass') return
    if (result?.dataset.status === 'fail') throw Error(result.textContent)
    await new Promise(resolve => setTimeout(resolve, 50))
  }
  throw Error('snapshot checks did not finish')
})

for (const columns of [1, 2]) {
  browserTest('animated reading with ' + columns + ' column(s) keeps chapter and selection positions', async ({columns}) => {
    await import('./src/paginator.js')
    const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
    const check = (condition, message) => { if (!condition) throw Error(message) }
    const until = async (test, message) => {
      for (let i = 0; i < 140; i++) {
        if (test()) return
        await wait(25)
      }
      throw Error(message)
    }
    const renderer = document.createElement('foliate-paginator')
    renderer.style.cssText = 'display:block;width:760px;height:400px'
    document.body.appendChild(renderer)
    for (const [attr, value] of Object.entries({
      flow:'paginated', gap:'4%', 'max-column-count':columns, 'column-threshold':'360px',
      'page-turn-mode':'curl', animated:'true', 'top-margin':'8px', 'bottom-margin':'12px',
    })) renderer.setAttribute(attr, value)
    const section = n => {
      const text = '<!doctype html><style>p {font:18px/1.4 serif;break-inside:avoid}</style>' +
        Array.from({length:150}, (_,i) => '<p>Chapter ' + n + ', line ' + i + '. Turn the page.</p>').join('')
      return {load: () => URL.createObjectURL(new Blob([text], {type:'text/html'}))}
    }
    renderer.open({dir:'ltr', sections:[section(1),section(2)]})
    const layer = renderer.shadowRoot.getElementById('curl-layer')
    const current = () => renderer.getContents()[0]
    const preview = n => renderer.shadowRoot.querySelector('[data-chapter-index="' + n + '"][data-ready]')
    const moves = []
    renderer.addEventListener('relocate', e => moves.push(e.detail.index))
    const turn = async (dir, expected, page) => {
      await wait(230)
      moves.length = 0
      const action = dir === 1 ? renderer.next() : renderer.prev()
      await wait(45)
      check(layer.style.visibility === 'visible', 'missing ' + renderer.getAttribute('page-turn-mode') + ' layer')
      check(!moves.length, 'reported progress before the turn finished')
      await action
      await wait(120)
      check(current().index === expected, 'wrong chapter ' + current().index)
      check(renderer.page === (page ?? renderer.pages - 2), 'wrong destination ' + renderer.page + '/' + renderer.pages)
      check(layer.style.visibility === 'hidden', 'stale turn layer')
      check(moves.length === 1 && moves[0] === expected, 'duplicate or missing progress ' + moves.join())
    }
    await renderer.goTo({index:0})
    await wait(410)
    for (const mode of ['slide','cover','curl']) {
      renderer.setAttribute('page-turn-mode',mode)
      await turn(1,0,2)
      await turn(-1,0,1)
    }
    await renderer.goTo({index:0,anchor:1})
    await until(() => preview(1), 'next chapter not prepared')
    await turn(1,1,1)
    await until(() => preview(0), 'previous chapter not prepared')
    await turn(-1,0,null)
    await renderer.goTo({index:0,anchor:0})
    await wait(420)
    const doc = current().doc
    const text = doc.querySelector('p')
    doc.getSelection().selectAllChildren(text)
    check(await renderer.advanceSelectionPage(doc), 'selection did not advance')
    check(current().doc === doc && doc.getSelection().toString() === text.textContent, 'selection or document lost')
    doc.getSelection().removeAllRanges()
    const swipe = () => {
      for (const [type, x] of [['start',700],['move',120],['end',120]]) {
        const e = new Event('touch' + type, {bubbles:true, cancelable:true})
        const point = {screenX:x, screenY:300, clientX:x, clientY:300}
        Object.assign(e, {changedTouches:[point], touches:type === 'end' ? [] : [point]})
        doc.body.dispatchEvent(e)
        if (type === 'move') check(e.defaultPrevented, 'swipe escaped to native momentum')
      }
    }
    swipe()
    swipe()
    await until(() => renderer.page === 4 && layer.style.visibility === 'hidden', 'fast swipes failed at ' + renderer.page)
    check(Math.abs(renderer.start - renderer.page * renderer.size) < 1, 'between pages')
    await renderer.goTo({index:1})
    check(!(await renderer.advanceSelectionPage(doc)), 'accepted stale selection')
    renderer.destroy()
  }, {columns})
}
