// Only detached source documents are eligible for quotations. Never read the
// live bilingual DOM, even when the selected text looks like the original.
(() => {
  const ignore = 'script,style,template,noscript,.translated-text,[data-translation-mark],[hidden]'
  const clean = s => s.replace(/\s+/g, ' ').trim()
  const original = node => {
    if (!node) return ''
    if (node.nodeType === 3) return node.parentElement?.closest(ignore) ? '' : node.data
    const copy = node.cloneNode(true)
    for (const el of copy.querySelectorAll(ignore)) el.remove()
    return copy.textContent ?? ''
  }
  const includesTranslation = range => {
    const parent = range.commonAncestorContainer
    const el = parent.nodeType === 1 ? parent : parent.parentElement
    return !!el?.closest('.translated-text,[data-translation-mark]') ||
      Array.from(el?.querySelectorAll('.translated-text,[data-translation-mark]') ?? [])
        .some(n => range.intersectsNode(n))
  }
  const read = async ({ kind, index, cfi, href, needle, start = 0, limit = 6000 }) => {
    const view = window.reader?.view
    const book = view?.book
    const missing = reason => ({index, reason, start, end:start, text:''})
    try {
      if (!book?.sections) return missing('unavailable')
      const current = view.lastLocation?.section?.current ?? view.renderer?.getContents?.()?.[0]?.index
      if (kind === 'order') return {
        current, sections: book.sections.flatMap((s,i) =>
          s.linear === 'no' ? [] : [{index:i,id:String(s.id ?? i)}])
      }
      let resolved
      if (kind === 'quote') {
        resolved = await view.resolveCFI(cfi)
        index = resolved.index
      } else if (kind === 'current') index = current
      else if (kind === 'href') index = (await view.resolveNavigation(href))?.index
      const section = book.sections[index]
      if (!section || section.linear === 'no') return missing('outside')
      if (!section.createDocument) return missing('unsupported')
      const doc = await section.createDocument()
      if (window.reader?.view !== view || !doc?.body) return missing('unavailable')
      const root = doc.body.querySelector('.textLayer') ?? doc.body
      const page = root === doc.body ? null : index + 1
      const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT)
      const nodes = []
      let total = 0
      for (let n = walker.nextNode(); n; n = walker.nextNode()) {
        if (!n.length || n.parentElement?.closest(ignore)) continue
        nodes.push({n, at:total})
        total += n.length
      }
      if (!nodes.length || !nodes.some(({n}) => n.data.trim()))
        return {...missing(page ? 'noTextLayer' : 'empty'), page}
      const atOffset = pos => nodes.findLast?.(v=>v.at<=pos) ??
        [...nodes].reverse().find(v=>v.at<=pos)
      let range
      if (kind === 'quote') {
        range = resolved.anchor(doc)
        const a = nodes.find(v=>v.n===range.startContainer)
        const b = nodes.find(v=>v.n===range.endContainer)
        if (!a || !b || range.collapsed || includesTranslation(range)) return missing('unresolved')
        start = a.at + range.startOffset
        limit = b.at + range.endOffset - start
      } else {
        if (!Number.isInteger(start) || start < 0 || start >= total) return missing('outside')
        limit = Math.min(Math.max(1,limit), 100000)
        const a = atOffset(start)
        let end = Math.min(total, start+limit)
        let b = atOffset(end-1)
        if (end < total && /[\uD800-\uDBFF]/.test(b.n.data[end-b.at-1])) {
          end += end-start > 1 ? -1 : 1
          b = atOffset(end-1)
        }
        range = doc.createRange()
        range.setStart(a.n,start-a.at)
        range.setEnd(b.n,end-b.at)
        limit = end-start
        cfi = view.getCFI(index,range)
      }
      // Translate a normalized quote back into UTF-16 offsets in source nodes.
      // Repeated fragments without a unique match cannot be attributed safely.
      if (needle != null) {
        if (kind !== 'quote' || typeof needle !== 'string' || !needle) return missing('unresolved')
        const raw = nodes.filter(({n,at})=>at < start+limit && at+n.length > start)
          .map(({n,at})=>n.data.slice(Math.max(0,start-at), start+limit-at)).join('')
        const chars = [], offsets = []
        for (let i=0; i<raw.length; i++) {
          if (/\s/.test(raw[i])) {
            if (!chars.length || chars[chars.length-1]===' ') continue
            chars.push(' ')
          } else chars.push(raw[i])
          offsets.push(start+i)
        }
        const normalized = chars.join('')
        const pos = normalized.indexOf(needle)
        if (pos<0 || pos!==normalized.lastIndexOf(needle)) return missing('ambiguous')
        start = offsets[pos]
        const end = offsets[pos+needle.length-1]+1
        limit = end-start
        const a = atOffset(start), b = atOffset(end-1)
        range = doc.createRange()
        range.setStart(a.n,start-a.at)
        range.setEnd(b.n,end-b.at)
        cfi = view.getCFI(index,range)
      }
      const text = clean(original(range.cloneContents()))
      const end = start+limit
      return {index,page,cfi,start,end,total,text,reason:!text ? 'empty' :
        kind !== 'quote' && end < total ? 'truncated' : null}
    } catch { return missing(kind === 'quote' ? 'unresolved' : 'readError') }
  }
  window.anxSource = {read, original, includesTranslation}
})()
