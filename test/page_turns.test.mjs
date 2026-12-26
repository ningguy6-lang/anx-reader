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
