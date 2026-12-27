import { isFootnoteReference } from './footnotes.js'

const languageOf = el => el?.getAttribute('lang') || el?.getAttribute('xml:lang')
const chinese = /^(?:zh|zho|chi|cmn|yue|lzh)(?:[-_]|$)/i
const otherCJK = /^(?:ja|jpn|ko|kor)(?:[-_]|$)/i
const kanaOrHangul = /[\u3041-\u3096\u30a1-\u30fa\uac00-\ud7a3]/
const han = /[\u3400-\u9fff\uf900-\ufaff]/g
const nonProse = 'nav, aside, header, footer, figure, figcaption, blockquote, pre, code, table, ' +
    'li, dl, h1, h2, h3, h4, h5, h6, [role="heading"], [role="doc-toc"], [role="doc-footnote"]'
const specialClass = /(?:^|[\s_:-])(?:title|subtitle|heading|caption|author|poem|poetry|verse|stanza|center|right|toc|footnotes?|endnotes?)\d*(?:$|[\s_-])/i
const noIndent = /(?:^|[\s_-])no-?indent(?:$|[\s_-])/i
const marker = /^(?:[〔【［(（\[]?(?:注\s*)?[0-9０-９一二三四五六七八九十百〇]{1,5}[〕】］)）\]]?|[①-⑳⁰¹²³⁴-⁹*†‡※]+)$/
const noteId = /(?:^|[\s_-])(?:fn|footnote|note|endnote|zhushi|zhu)[-_]?\d*(?:$|[\s_-])/i
const noteClass = /(?:^|[\s_-])(?:noteref|fnref|footnoteref|footnote|sup)\d*(?:$|[\s_-])/i

const isChinese = (el, sample, language) => {
    if (!sample || kanaOrHangul.test(sample)) return false
    const count = sample.match(han)?.length ?? 0
    if (!count || count * 2 < (sample.match(/[a-z]/gi)?.length ?? 0)) return false
    const declared = el.closest('[lang], [*|lang]')
    const lang = languageOf(declared) || language
    if (chinese.test(lang)) return true
    // Some Chinese EPUBs ship with an English template or no language.
    // Require stronger text evidence there and respect explicit passages.
    return !otherCJK.test(lang) && count >= 8
        && (!declared || declared.matches('html, body'))
}

const specialBlock = el => specialClass.test(el.className)
    || specialClass.test(el.getAttribute('epub:type'))

// Keep the spine and its text nodes intact. The same annotations are used by
// live pages, adjacent chapter previews and reflows after changing a setting.
export const prepareTypography = (doc, bookLanguage) => {
    const { body, documentElement: root, defaultView: win } = doc
    if (!body || !win) return
    const language = languageOf(body) || languageOf(root)
        || (Array.isArray(bookLanguage) ? bookLanguage[0] : bookLanguage) || ''
    const verticalBook = win.getComputedStyle(body).writingMode.startsWith('vertical')
    const prose = [], notes = [], wrappers = []
    // Read all publisher styles before changing attributes to avoid forcing a
    // layout for every paragraph or reference in a long chapter.
    for (const el of body.querySelectorAll('p, div')) {
        if (el.localName === 'div' && Array.from(el.children).some(child =>
            !child.matches('a, span, b, em, i, strong, small, sup, sub, ruby, u, font, img'))) continue
        const sample = el.textContent.slice(0, 384)
        if (!isChinese(el, sample, language) || el.closest(nonProse)
            || specialBlock(el) || specialBlock(el.parentElement)
            || el.querySelector('br, svg, math')) continue
        const css = win.getComputedStyle(el)
        if (/center|right|end/.test(css.textAlign) || css.whiteSpace.startsWith('pre')
            || (!verticalBook && css.writingMode.startsWith('vertical'))) continue
        const indented = /^[\t\n\r ]*[\u3000\u00a0]/.test(sample) || noIndent.test(el.className)
        prose.push([el, indented])
    }
    for (const a of body.querySelectorAll('a[href]')) {
        const href = a.getAttribute('href').trim()
        if (!href || /^(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(href) || a.closest('nav, [role="doc-toc"]')) continue
        const ref = isFootnoteReference(a)
        if (ref.backlink || a.querySelector('img, svg, math')) continue
        const text = a.textContent.trim()
        const number = marker.test(text)
        if (!ref.yes && (!number || !href.includes('#') || a.closest('aside')
            || !(noteId.test(href.split('#').pop()) || noteClass.test(a.className) || ref.maybe()))) continue
        if (number) {
            for (let p = a.parentElement; p?.matches('sup, span, small')
                && p.children.length === 1 && p.textContent.trim() === text; p = p.parentElement)
                wrappers.push(p)
        }
        notes.push([a, number])
    }
    for (const [el, indented] of prose) el.dataset.anxProse = indented ? 'indented' : 'zh'
    for (const [a, number] of notes) a.dataset.anxNote = number ? 'mark' : 'text'
    for (const el of wrappers) el.dataset.anxNoteWrapper = ''
}

const luminance = hex => {
    const channels = hex.match(/../g).map(c => {
        const x = parseInt(c, 16) / 255
        return x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4
    })
    return channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722
}

export const linkStyles = (background, image, original) => {
    // Flutter passes #rrggbbaa, including "ff" on opaque paper.
    const match = /^#([0-9a-f]{6})([0-9a-f]{2})?$/i.exec(background)
    const paper = match?.[1] ?? 'ffffff'
    const backing = !match || (match[2] && match[2].toLowerCase() !== 'ff')
        || (image && image !== 'none')
    const y = luminance(paper)
    const dark = y < 0.18
    const ink = (lightColor, darkColor) => {
        const candidate = dark ? darkColor : lightColor
        const l = luminance(candidate)
        const ratio = (Math.max(y, l) + 0.05) / (Math.min(y, l) + 0.05)
        return ratio >= 4.5 ? '#' + candidate : dark ? '#fff' : '#000'
    }
    const link = ink('1a5fb4', '7ab8ff')
    const note = ink('b33422', 'ff9987')
    // Leave the publisher's own link decoration and ink in place on light paper.
    const priority = original && !dark && !backing ? '' : '!important'
    return `
    :where(a:link, a:visited):where(:not([data-anx-note])) {
        color: ${link} ${priority};
        text-decoration: underline ${original ? '' : '!important'};
        ${backing ? `background-color: #${paper} !important;` : ''}
    }
    :where(a[data-anx-note]) {
        color: ${note} ${priority};
        text-decoration: none ${original ? '' : '!important'};
    }
    ${original ? '' : `
    :where(a[data-anx-note="mark"]) {
        padding-inline: .15em;
    }
    [data-anx-note-wrapper], a[data-anx-note="mark"] :is(sup, span, small, font) {
        display: inline !important;
        font-size: inherit !important;
        vertical-align: baseline !important;
        line-height: 0 !important;
        text-decoration: none !important;
    }
    a[data-anx-note="mark"] :is(sup, span, small, font) {
        color: inherit !important;
    }
    a[data-anx-note="mark"] {
        /* A zero line box must not collapse the hit area of an inline-block. */
        display: inline !important;
        font-size: .65em !important;
        vertical-align: .52em !important;
        line-height: 0 !important;
        font-variant-numeric: lining-nums;
        letter-spacing: normal;
        white-space: nowrap;
    }`}`
}

export const chineseStyles = ({ fontName, textIndent, autoIndent, paragraphSpacing, textAlign }) => {
    const indent = textIndent < 0 ? '' : `text-indent: ${autoIndent ? 2 : textIndent}em !important;`
    const gap = paragraphSpacing * 0.625
    // A 13px base at the reader's default 140% zoom gives 18.2px body type.
    // Keep the user's zoom, selected book font, margins and paper independent.
    return `
    html:where(:not([data-anx-vertical])) :where([data-anx-prose]) {
        ${fontName === 'auto' ? `font-family: "Songti SC", "STSong", "Songti TC",
            "Noto Serif CJK SC", "Source Han Serif SC", SimSun, serif !important;` : ''}
        font-size: .8125rem !important;
        line-break: strict;
        word-break: normal;
        text-justify: inter-character;
        margin-block-start: ${gap}em !important;
        margin-block-end: ${gap}em !important;
        ${['center', 'right'].includes(textAlign) ? 'text-indent: 0 !important;' : indent}
    }
    html:where(:not([data-anx-vertical])) :where([data-anx-prose="indented"]) {
        ${textIndent < 0 ? '' : 'text-indent: 0 !important;'}
    }`
}
