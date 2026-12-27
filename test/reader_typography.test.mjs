import { crc32 } from 'node:zlib'
import { browserTest } from './foliate_browser.mjs'

// A small, uncompressed EPUB made entirely in memory. No library or network.
const epub = files => {
  const local = [], central = []
  let offset = 0
  for (const [path, text] of Object.entries(files)) {
    const name = Buffer.from(path), data = Buffer.from(text)
    const entry = Buffer.alloc(30)
    entry.writeUInt32LE(0x04034b50)
    entry.writeUInt16LE(20, 4)
    entry.writeUInt32LE(crc32(data), 14)
    entry.writeUInt32LE(data.length, 18)
    entry.writeUInt32LE(data.length, 22)
    entry.writeUInt16LE(name.length, 26)
    const record = Buffer.alloc(46)
    record.writeUInt32LE(0x02014b50)
    record.writeUInt16LE(20, 4)
    entry.copy(record, 6, 4)
    record.writeUInt32LE(offset, 42)
    local.push(entry, name, data)
    central.push(record, name)
    offset += 30 + name.length + data.length
  }
  const end = Buffer.alloc(22), index = Buffer.concat(central)
  end.writeUInt32LE(0x06054b50)
  for (const i of [8, 10]) end.writeUInt16LE(central.length / 2, i)
  end.writeUInt32LE(index.length, 12)
  end.writeUInt32LE(offset, 16)
  return Buffer.concat([...local, index, end]).toString('base64')
}

const chapter = (body, lang = '') => `<html xmlns="http://www.w3.org/1999/xhtml"
  xmlns:epub="http://www.idpf.org/2007/ops" ${lang}>
  <head><title>示例</title><style>
    p { text-indent: 2em; line-height: 1.85; font-family: Georgia, serif; }
    .printed { font-size: .65em; vertical-align: super; color: #ae3622; display: inline-block;
      border-left: 1px solid #a7794a; text-decoration: none; }
    .byline { text-align: center; }
    .bookLink { color: #563418; text-decoration: none; }
  </style></head><body>${body}</body></html>`

const data = epub({
  mimetype: 'application/epub+zip',
  'META-INF/container.xml': `<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
    <rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`,
  'book.opf': `<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
    <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
      <dc:identifier id="id">fixture</dc:identifier><dc:title>示例</dc:title><dc:language>zh-CN</dc:language>
    </metadata>
    <manifest>
      <item id="one" href="one.xhtml" media-type="application/xhtml+xml"/>
      <item id="two" href="two.xhtml" media-type="application/xhtml+xml"/>
    </manifest>
    <spine><itemref idref="one"/><itemref idref="two"/></spine>
  </package>`,
  'one.xhtml': chapter(`
    <p id="body">临江听雨，远山入画。<a id="ref" class="printed" epub:type="noteref" href="#n">17</a>夜灯照书，明月映水。</p>
    <p id="other">江上有舟。<sup id="wrap"><a href="#n" id="outside">18</a></sup>舟中有人。
      <a href="#n" id="inside"><sup>19</sup></a><a href="#n" role="doc-noteref" id="role">〔20〕</a>
      <a href="two.xhtml#note-21" id="legacy">21</a></p>
    <p id="spaces">　　已有两字缩进，保留原文。</p>
    <p id="noindent" class="no-indent">前文未完，接上段。</p>
    <p id="targetOnly">舟行江上，风动水纹。<a id="plain" href="#n">23</a></p>
    <p id="baseline">舟行江上，风动水纹。</p>
    <p id="nested">临江书屋。<sup><span><a id="double" href="#n"><span style="color:blue">24</span></a></span></sup></p>
    <p id="byline" class="byline">江南居士</p>
    <p id="poem" class="verse">细雨落轻舟。</p>
    <section epub:type="z3998:poem"><p id="stanza">灯影摇清波。</p></section>
    <figure><figcaption><p id="caption">图一 江上风景</p></figcaption></figure>
    <p id="vertical" style="writing-mode:vertical-rl">横排里的竖排题字</p>
    <p id="latin">Latin text with one Chinese word 书.</p>
    <p id="japanese" xml:lang="ja">漢字仮名交じり文。</p>
    <p id="kanji" xml:lang="ja">東京国立博物館所蔵品</p>
    <p id="english" lang="en">标了外语的中文书名不缩进</p>
    <ul><li><p id="list">目录条目</p></li></ul>
    <table><tr><td><p id="cell">表中内容</p></td></tr></table>
    <div id="prose">另起一段，江岸灯火。</div>
    <p><a class="bookLink" id="ordinary" href="two.xhtml#title">2</a>
      <a href="#ref" role="doc-backlink" id="back"><sup>22</sup></a>
      <a href="https://example.invalid/#fn1" id="external">1</a>
      <a href="#n" epub:type="glossref" id="word">江南</a>
      x<sup id="power">2</sup></p>
    <aside id="n" epub:type="footnote"><p>这里是注释正文。</p></aside>`),
  'two.xhtml': chapter(`<h1 id="title">下卷</h1><p id="next">江南溪上行，雨后见青山。</p>
    <aside id="note-21" epub:type="footnote"><p>跨章注释。</p></aside>`, 'lang="en"'),
})

browserTest('Chinese prose and footnote layout survives reflow and book navigation', async ({ data }) => {
  const check = (ok, msg) => { if (!ok) throw Error(msg) }
  const near = (actual, expected, what) =>
    check(Math.abs(parseFloat(actual) - expected) < 0.08, what + ': ' + actual + ' instead of ' + expected)
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
  const until = async (fn, msg) => {
    for (let i = 0; i < 100; i++) {
      if (fn()) return
      await wait(40)
    }
    throw Error(msg)
  }
  const bytes = Uint8Array.from(atob(data), c => c.charCodeAt(0))
  const local = window.fetch
  window.fetch = (url, init) => url === '/fixture.epub' ? Promise.resolve(new Response(bytes)) : local(url, init)
  document.body.style.cssText = 'width:490px;height:580px;margin:0'
  const dialog = document.getElementById('footnote-dialog')
  dialog.style.cssText = 'position:fixed;width:400px;height:200px;z-index:10'
  dialog.querySelector('main').style.height = '100%'
  const style = {
    pageTurnStyle: 'scroll', writingMode: 'horizontal-tb', fontName: 'auto', fontPath: '',
    fontSize: 1.4, fontWeight: 400, spacing: 1.8, columnThreshold: 720, sideMargin: 6,
    topMargin: 10, bottomMargin: 10, maxColumnCount: 1, backgroundImage: 'none',
    useBookStyles: false, chineseTypography: true, autoIndent: true, fontColor: '#343434ff',
    backgroundColor: '#fbfbf3ff', paragraphSpacing: 1, letterSpacing: 0, textIndent: 0,
    justify: true, textAlign: 'auto', headingFontSize: 1,
  }
  history.replaceState(null, '', '?' + new URLSearchParams({
    url: JSON.stringify('/fixture.epub'), style: JSON.stringify(style),
    readingRules: JSON.stringify({ convertChineseMode: 'none' }),
  }))
  let loaded = false, closed = 0
  window.flutter_inappwebview = { callHandler(name) {
    if (name === 'onLoadEnd') loaded = true
    if (name === 'onFootnoteClose') closed++
  } }
  await import('./src/source-reader.js')
  await import('./src/book.js')
  await until(() => loaded, 'EPUB did not open')
  const { view } = window.reader
  const current = () => view.renderer.getContents()[0]
  const { doc } = current()
  const el = id => doc.getElementById(id)
  const css = id => doc.defaultView.getComputedStyle(el(id))
  const set = async overrides => {
    window.changeStyle({ ...style, customCSSEnabled: false, ...overrides })
    await wait(90)
  }
  await doc.fonts.ready
  const original = doc.body.textContent
  const selection = doc.createRange()
  selection.setStart(el('body').firstChild, 1)
  selection.setEnd(el('body').lastChild, 4)
  const cfi = view.getCFI(0, selection)
  const selectedText = selection.toString()
  for (const id of ['body', 'other', 'prose']) {
    const p = css(id)
    check(p.fontFamily.includes('Songti SC'), id + ' font ' + p.fontFamily)
    near(p.fontSize, 18.2, id + ' body size')
    near(p.lineHeight, 32.76, id + ' leading')
    near(p.textIndent, 36.4, id + ' indent')
    near(p.marginBlockEnd, 11.375, id + ' gap')
  }
  for (const id of ['spaces', 'noindent', 'byline', 'poem', 'stanza', 'latin', 'japanese',
    'kanji', 'english', 'list', 'cell', 'caption', 'vertical'])
    near(css(id).textIndent, 0, id + ' unexpected indent')
  for (const id of ['latin', 'japanese', 'english', 'cell', 'byline', 'poem'])
    near(css(id).fontSize, 22.4, id + ' unexpectedly resized')
  for (const id of ['ref', 'role', 'outside', 'inside', 'legacy', 'plain', 'double']) {
    const n = css(id)
    check(n.color === 'rgb(179, 52, 34)', id + ' ink ' + n.color)
    check(n.backgroundColor === 'rgba(0, 0, 0, 0)', id + ' background')
    check(n.textDecorationLine === 'none', id + ' decoration')
    near(n.fontSize, 11.83, id + ' size')
    near(n.lineHeight, 0, id + ' line box')
    check(parseFloat(n.verticalAlign) > 0, id + ' baseline')
  }
  const ref = el('ref').getBoundingClientRect()
  check(ref.height > 9 && ref.width > 8, 'collapsed note hit box ' + ref.height)
  check(doc.elementFromPoint(ref.left + ref.width / 2, ref.top + ref.height / 2)?.closest('a') === el('ref'),
    'note cannot be hit at the printed number')
  near(el('targetOnly').getBoundingClientRect().height, el('baseline').getBoundingClientRect().height,
    'note shifted the line height')
  const nested = doc.defaultView.getComputedStyle(el('double').firstChild)
  near(nested.fontSize, 11.83, 'stacked super')
  check(nested.color === css('double').color, 'nested blue ink')
  near(css('ref').borderLeftWidth, 1, 'publisher divider')
  near(doc.defaultView.getComputedStyle(el('inside').firstChild).fontSize, 11.83, 'nested super')
  check(css('wrap').verticalAlign === 'baseline', 'doubled super')
  const wordParent = doc.defaultView.getComputedStyle(el('word').parentElement)
  near(css('word').fontSize, parseFloat(wordParent.fontSize), 'word reference')
  check(css('power').verticalAlign === 'super', 'exponent')
  for (const id of ['back', 'ordinary', 'external']) {
    check(css(id).textDecorationLine.includes('underline'), id + ' lost normal link')
    check(css(id).backgroundColor === 'rgba(0, 0, 0, 0)', id + ' spurious backing')
  }
  await set({ backgroundColor: '#040404ff', fontColor: '#feffebff' })
  check(css('ref').color === 'rgb(255, 153, 135)', 'dark note')
  check(css('ordinary').color === 'rgb(122, 184, 255)', 'dark link')
  await set({ fontName: 'system', fontSize: 1.6, autoIndent: false, textIndent: 0 })
  check(css('body').fontFamily.includes('system-ui'), 'system font ignored')
  near(css('body').fontSize, 20.8, 'zoom')
  near(css('body').textIndent, 0, 'manual flush')
  await set({ fontName: 'book' })
  check(css('body').fontFamily.includes('Georgia'), 'explicit publisher font ignored')
  near(css('body').textIndent, 36.4, 'book font with reader layout')
  await set({ fontName: 'anxFontTest' })
  check(css('body').fontFamily.includes('anxFontTest'), 'imported font ignored')
  await set({ autoIndent: false, textIndent: 1.5 })
  near(css('body').textIndent, 27.3, 'manual indent')
  near(css('spaces').textIndent, 0, 'double indent')
  await set({ autoIndent: false, textIndent: -0.5 })
  near(css('body').textIndent, 36.4, 'publisher indent option')
  await set({ customCSSEnabled: true, customCSS: 'p { font-size: 21px !important; text-indent: 7px !important; }' })
  near(css('body').fontSize, 21, 'custom CSS size')
  near(css('body').textIndent, 7, 'custom CSS indent')
  await set({ useBookStyles: true })
  near(css('body').fontSize, 16, 'original size')
  near(css('body').lineHeight, 29.6, 'publisher leading')
  near(css('body').textIndent, 32, 'publisher indent')
  check(css('ref').color === 'rgb(174, 54, 34)', 'publisher ink')
  check(css('ref').textDecorationLine === 'none', 'publisher decoration')
  check(css('ordinary').color === 'rgb(86, 52, 24)', 'publisher link ink')
  check(css('ordinary').textDecorationLine === 'none', 'publisher link decoration')
  await set({ chineseTypography: false })
  near(css('body').fontSize, 22.4, 'custom size')
  near(css('body').textIndent, 0, 'custom indent')
  await set({ writingMode: 'vertical-rl' })
  near(css('body').fontSize, 22.4, 'vertical size')
  await set({})
  near(css('body').fontSize, 18.2, 'back to horizontal')
  check(doc.body.textContent === original, 'book text changed')
  check(view.resolveCFI(cfi).anchor(doc).toString() === selectedText, 'saved highlight moved')
  for (const id of ['ref', 'plain', 'outside', 'legacy']) {
    el(id).click()
    await until(() => window.isFootNoteOpen(), id + ' did not open')
    const note = dialog.querySelector('foliate-view').renderer.getContents()[0]
    const expected = id === 'legacy' ? '跨章注释。' : '这里是注释正文。'
    check(note.doc.body.textContent.trim() === expected, id + ' wrong footnote')
    if (id === 'ref') {
      await set({ backgroundColor: '#040404ff', fontColor: '#feffebff' })
      check(note.doc.defaultView.getComputedStyle(note.doc.querySelector('p')).color === 'rgb(254, 255, 235)',
        'note did not pick up the dark theme')
      dialog.click()
      await set({})
    }
    else window.closeFootNote()
    check(!window.isFootNoteOpen() && !dialog.querySelector('foliate-view'), 'note still open')
    check(current().index === 0, 'note navigated away')
  }
  check(closed === 4, 'missing or duplicate note dismissal')
  el('ordinary').click()
  await until(() => current()?.index === 1 && current().doc.getElementById('next'), 'normal link did not navigate')
  const next = current().doc
  near(next.defaultView.getComputedStyle(next.getElementById('next')).textIndent, 36.4, 'English template')
  await view.goTo(cfi)
  await until(() => current()?.index === 0, 'did not return to the original CFI')
  check(view.resolveCFI(cfi).anchor(current().doc).toString() === selectedText, 'saved highlight after reload')
}, { data })
