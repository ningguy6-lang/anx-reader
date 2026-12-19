// One read-along session in the active WebView. Previews are kept in memory.
// No CSS, HTML or executable instruction comes from a translation provider.
(() => {
  const blocks = 'p,li,blockquote,h1,h2,h3,h4,h5,h6,td,th,figcaption,dt,dd,div,section,article'
  const ignore = 'script,style,pre,code,math,svg,nav,template,noscript,[hidden],.translated-text'
  const clean = text => text.replace(/\s+/g, ' ').trim()

  // Snapshot original text before adding any translated nodes. Use the same
  // keys for detached chapter previews and a chapter opened in the paginator.
  const snapshot = (doc, section, fixed = false) => {
    const rows = []
    const pdf = doc.body?.querySelector('.textLayer')
    const elements = pdf ? [pdf] : Array.from(doc.body?.querySelectorAll(blocks) || [])
    if (!elements.length && doc.body) elements.push(doc.body)
    for (const element of elements) {
      if (!pdf && (element.closest(ignore) || element.querySelector(blocks))) continue
      // Some EPUBs wrap a whole chapter in one paragraph. A shared element
      // rectangle would schedule every chunk as soon as page one appeared.
      // Use actual text ranges without splitting the source or changing CFIs.
      if (!fixed && element.textContent.length > 1800) {
        const walker = doc.createTreeWalker(element, NodeFilter.SHOW_TEXT)
        for (let node = walker.nextNode(); node; node = walker.nextNode()) {
          if (node.parentElement.closest(ignore)) continue
          const raw = node.textContent
          for (let start = 0; start < raw.length;) {
            let end = Math.min(start + 640, raw.length)
            if (end < raw.length) {
              const space = raw.lastIndexOf(' ', end)
              if (space > start + 320) end = space
              if (/[\uD800-\uDBFF]/.test(raw[end - 1])) --end
            }
            const text = clean(raw.slice(start, end))
            if (text) {
              const range = doc.createRange()
              range.setStart(node, start)
              range.setEnd(node, end)
              const key = JSON.stringify([section, rows.length, start, text])
              rows.push({ element, range, text, key, index: rows.length })
            }
            start = end
          }
        }
        continue
      }
      const clone = element.cloneNode(true)
      for (const child of clone.querySelectorAll(ignore)) child.remove()
      const source = clean(pdf
        ? Array.from(clone.querySelectorAll('span'), s => s.textContent).join(' ')
        : clone.textContent || '')
      if (!source) continue
      const index = rows.length
      for (let offset = 0; offset < source.length;) {
        let end = Math.min(source.length, offset + 3000)
        if (end < source.length) {
          const space = source.lastIndexOf(' ', end)
          if (space > offset + 1500) end = space
          if (/[\uD800-\uDBFF]/.test(source[end - 1])) end--
        }
        const text = source.slice(offset, end).trim()
        const key = JSON.stringify([section, index, offset, text])
        rows.push({ element, text, key, index: rows.length, fixed })
        offset = end
      }
    }
    return rows
  }

  const nearby = (rows, batch, limit, scope) => {
    if (!limit) return ''
    let before = '', after = ''
    const half = scope === 'before' ? limit : Math.floor((limit - 4) / 2)
    for (let i = batch[0].index - 1; i >= 0 && before.length < half; --i)
      before = rows[i].text + '\n' + before
    if (scope === 'before') return before.slice(-limit)
    for (let i = batch[batch.length - 1].index + 1; i < rows.length && after.length < half; ++i)
      after += '\n' + rows[i].text
    if (!before && !after) return ''
    return before.slice(-half) + ' … ' + after.slice(0, half)
  }

  // A page is the actual visible spread (or one viewport in scrolling mode).
  // Never infer visibility from y alone in a multi-column document.
  const pageFor = (element, viewport, ahead) => {
    const { origin, size, mapRect } = viewport
    if (!Number.isFinite(size) || size <= 0) return -1
    const end = origin + size * (1 + ahead)
    for (const rect of element.getClientRects()) {
      if (!rect.width || !rect.height) continue
      const { left, right } = mapRect(rect)
      if (right > origin + 0.5 && left < end - 0.5)
        return Math.max(0, Math.floor((left - origin) / size))
    }
    return -1
  }

  const viewportFor = renderer => {
    if (renderer.getTranslationWindow) return renderer.getTranslationWindow()
    const { size, start, scrolled, vertical, page, pages } = renderer
    const y = scrolled !== vertical
    return { size, origin: scrolled ? start : start - size,
      remaining: Math.max(0, pages - page - 2),
      mapRect: r => y ? { left: r.top, right: r.bottom } : r }
  }

  const display = (row, translation, mode) => {
    const el = row.element
    if (row.rendered === translation && row.mode === mode) return
    row.rendered = translation
    row.mode = mode
    let node = row.node
    if (!node) {
      node = el.ownerDocument.createElement('span')
      node.className = 'translated-text'
      node.setAttribute('data-translation-mark', '1')
      node.style.cssText = 'display:block;margin-block:0.35em;white-space:pre-wrap;overflow-wrap:anywhere'
      el.appendChild(node)
      row.node = node
    }
    node.textContent = translation
    // Preserve text nodes and inline markup for bookmarks and annotations.
    if (mode === 'translation-only' && !row.original) {
      const style = el.ownerDocument.defaultView.getComputedStyle(el)
      node.style.fontSize = style.fontSize
      node.style.lineHeight = style.lineHeight
      row.original = [el, ...el.children].filter(n => n !== node)
        .map(n => [n, n.getAttribute('style')])
      el.style.setProperty('font-size', '0', 'important')
      el.style.setProperty('line-height', '0', 'important')
      for (const child of el.children) {
        if (child !== node && !child.matches('img,svg,video'))
          child.style.setProperty('display', 'none', 'important')
      }
    } else if (mode === 'bilingual') restore(row)
  }

  const restore = row => {
    if (!row.original) return
    for (const [el, style] of row.original) {
      if (style == null) el.removeAttribute('style')
      else el.setAttribute('style', style)
    }
    row.original = null
  }

  class Session {
    constructor(view, options) {
      this.view = view
      this.cache = new Map()
      this.documents = new WeakMap()
      this.current = []
      this.revision = 0
      this.schedule = () => {
        this.revision++
        clearTimeout(this.timer)
        if (!this.running && !this.paused && !this.closed)
          this.timer = setTimeout(() => this.run(), 160)
      }
      view.renderer.addEventListener('relocate', this.schedule)
      view.renderer.addEventListener('load', this.schedule)
      window.addEventListener('resize', this.schedule)
      this.update(options)
    }

    update(options) {
      this.options = options
      this.paused = false
      for (const row of this.current)
        if (row.node) display(row, row.rendered, options.mode)
      this.schedule()
    }

    stop() {
      this.closed = true
      clearTimeout(this.timer)
      this.view.renderer?.removeEventListener('relocate', this.schedule)
      this.view.renderer?.removeEventListener('load', this.schedule)
      window.removeEventListener('resize', this.schedule)
      this.panel?.remove()
      for (const row of this.current) {
        restore(row)
        row.node?.remove()
      }
      this.cache.clear()
    }

    // Fixed-layout documents (including PDF text layers) cannot reflow.
    // Keep the source page intact and show a scrollable translation over it.
    showFixed(rows) {
      if (!this.panel) {
        this.panel = document.createElement('div')
        this.panel.className = 'translated-text'
        this.panel.style.cssText = 'position:fixed;inset:auto 0 0;z-index:12;overflow:auto;padding:18px;box-sizing:border-box;background:Canvas;color:CanvasText;white-space:pre-wrap;font:18px/1.6 sans-serif;user-select:text'
        document.body.appendChild(this.panel)
      }
      // Leave the reader's top tap region accessible to stop or turn pages.
      this.panel.style.height = this.options.mode === 'bilingual' ? '36%' : '88%'
      this.panel.textContent = rows.map(row => this.cache.get(row.key)).filter(Boolean).join('\n\n')
    }

    render(rows) {
      if (rows[0]?.fixed) return this.showFixed(this.current)
      const excerpts = rows.filter(row => row.range)
      if (excerpts.length) this.showFixed(excerpts)
      const groups = new Map()
      for (const row of rows) {
        if (row.range) continue
        if (!groups.has(row.element)) groups.set(row.element, [])
        groups.get(row.element).push(row)
      }
      for (const group of groups.values()) {
        const parts = group.map(row => this.cache.get(row.key))
        if (parts.every(Boolean)) display(group[0], parts.join(' '), this.options.mode)
      }
    }

    async process(rows, selected, page, revision) {
      const visible = page === 0
      if (visible && selected.some(row => this.cache.has(row.key))) this.render(selected)
      const pending = selected.filter(row => !row.node && !this.cache.has(row.key))
      for (let i = 0; i < pending.length;) {
        if (this.closed || revision !== this.revision) return
        const batch = []
        let length = 0
        while (i < pending.length && batch.length < this.options.batchSize) {
          const row = pending[i]
          if (length + row.text.length > 3200) break
          length += row.text.length
          batch.push(row)
          ++i
        }
        const answer = await window.flutter_inappwebview.callHandler('translateReadingBatch', {
          id: this.options.id,
          parts: batch.map(row => row.text),
          page, context: nearby(rows, batch, this.options.context, this.options.contextScope),
        })
        if (this.closed) return
        if (!Array.isArray(answer) || answer.length !== batch.length ||
            answer.some(s => typeof s !== 'string' || !s.trim())) throw Error('Incomplete translation')
        for (const [n, row] of batch.entries()) {
          this.cache.set(row.key, answer[n])
          if (this.cache.size > 500) this.cache.delete(this.cache.keys().next().value)
        }
        if (revision !== this.revision) return
        if (visible) this.render(selected)
      }
    }

    async run() {
      if (this.closed || this.running || this.paused) return
      const revision = this.revision
      const { renderer, book, isFixedLayout } = this.view
      const { ahead } = this.options
      this.running = true
      try {
        const viewport = viewportFor(renderer)
        const documents = renderer.getContents().filter(item => item.doc?.body)
        const pages = Array.from({ length: ahead + 1 }, () => [])
        let section = this.view.lastLocation?.section?.current ?? 0
        const current = []
        for (const { doc, index } of documents) {
          if (isFixedLayout) {
            const frame = doc.defaultView?.frameElement?.getBoundingClientRect()
            if (frame && (frame.bottom <= 0 || frame.top >= window.innerHeight ||
                frame.right <= 0 || frame.left >= window.innerWidth)) continue
          }
          section = index ?? section
          let rows = this.documents.get(doc)
          if (!rows) {
            rows = snapshot(doc, section, isFixedLayout)
            this.documents.set(doc, rows)
          }
          current.push(...rows)
          const buckets = new Map()
          for (const row of rows) {
            const page = isFixedLayout ? 0 : pageFor(row.range ?? row.element, viewport, ahead)
            if (page < 0 || page > ahead) continue
            if (!buckets.has(page)) buckets.set(page, [])
            buckets.get(page).push(row)
          }
          for (const [page, selected] of buckets) pages[page].push({ rows, selected })
        }
        const first = pages[0][0]?.selected[0]
        if (this.first !== first) {
          this.panel?.remove()
          this.panel = null
          this.first = first
        }
        this.current = current
        for (const [page, groups] of pages.entries()) {
          for (const { rows, selected } of groups) {
            if (this.closed || revision !== this.revision) return
            await this.process(rows, selected, page, revision)
          }
        }
        // Unopened chapters have no layout yet. Limit their preview by the
        // observed characters per screen, then re-use it when they are loaded.
        if (!current.length || !Number.isFinite(viewport.remaining) || isFixedLayout) return
        const visibleChars = pages[0].flatMap(group => group.selected)
          .reduce((sum, row) => sum + row.text.length, 0)
        let budget = Math.min(2400, Math.max(500, visibleChars)) *
          Math.max(0, ahead - viewport.remaining)
        for (let i = 1; budget > 0 && i <= ahead; i++) {
          if (this.closed || revision !== this.revision) return
          const next = book.sections[section + i]
          if (!next?.createDocument || next.linear === 'no') continue
          let rows
          try {
            rows = snapshot(await next.createDocument(), section + i)
          } catch { break }
          const preview = []
          for (const row of rows) {
            if (budget <= 0) break
            preview.push(row)
            budget -= row.text.length
          }
          await this.process(rows, preview, i, revision)
        }
      } catch {
        if (!this.closed) {
          this.paused = true
          window.flutter_inappwebview.callHandler('readingTranslationPaused', this.options.id)
        }
      } finally {
        this.running = false
        if (!this.closed && revision !== this.revision) this.schedule()
      }
    }
  }

  let active
  window.stopReadingTranslation = view => {
    if (!view || view === active?.view) {
      active?.stop()
      active = null
    }
  }
  window.setReadingTranslation = options => {
    const view = window.reader?.view
    if (!options || !view?.renderer) return window.stopReadingTranslation()
    if (active?.view === view && active.options.id === options.id) active.update(options)
    else {
      window.stopReadingTranslation()
      active = new Session(view, options)
    }
  }
})()
