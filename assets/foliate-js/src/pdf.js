/* global pdfjsLib */

// https://github.com/mozilla/pdf.js/blob/f04967017f22e46d70d11468dd928b4cdc2f6ea1/web/text_layer_builder.css
const textLayerBuilderCSS = `
/* Copyright 2014 Mozilla Foundation
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

:root {
  --highlight-bg-color: rgb(180 0 170);
  --highlight-selected-bg-color: rgb(0 100 0);
}

@media screen and (forced-colors: active) {
  :root {
    --highlight-bg-color: Highlight;
    --highlight-selected-bg-color: ButtonText;
  }
}

.textLayer {
  position: absolute;
  text-align: initial;
  inset: 0;
  overflow: hidden;
  opacity: 0.25;
  line-height: 1;
  text-size-adjust: none;
  forced-color-adjust: none;
  transform-origin: 0 0;
  z-index: 2;
}

.textLayer :is(span, br) {
  color: transparent;
  position: absolute;
  white-space: pre;
  cursor: text;
  transform-origin: 0% 0%;
}

/* Only necessary in Google Chrome, see issue 14205, and most unfortunately
 * the problem doesn't show up in "text" reference tests. */
/*#if !MOZCENTRAL*/
.textLayer span.markedContent {
  top: 0;
  height: 0;
}
/*#endif*/

.textLayer .highlight {
  margin: -1px;
  padding: 1px;
  background-color: var(--highlight-bg-color);
  border-radius: 4px;
}

.textLayer .highlight.appended {
  position: initial;
}

.textLayer .highlight.begin {
  border-radius: 4px 0 0 4px;
}

.textLayer .highlight.end {
  border-radius: 0 4px 4px 0;
}

.textLayer .highlight.middle {
  border-radius: 0;
}

.textLayer .highlight.selected {
  background-color: var(--highlight-selected-bg-color);
}

.textLayer ::selection {
  /*#if !MOZCENTRAL*/
  background: blue;
  /*#endif*/
  background: AccentColor; /* stylelint-disable-line declaration-block-no-duplicate-properties */
}

/* Avoids https://github.com/mozilla/pdf.js/issues/13840 in Chrome */
/*#if !MOZCENTRAL*/
.textLayer br::selection {
  background: transparent;
}
/*#endif*/

.textLayer .endOfContent {
  display: block;
  position: absolute;
  inset: 100% 0 0;
  z-index: -1;
  cursor: default;
  user-select: none;
}

.textLayer .endOfContent.active {
  top: 0;
}
`

//https://github.com/mozilla/pdf.js/blob/d64f223d034ad74fb62571c3acff566d25eca413/web/annotation_layer_builder.css
const annotationLayerBuilderCSS = `
/* Copyright 2014 Mozilla Foundation
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

:root {
  --annotation-unfocused-field-background: url("data:image/svg+xml;charset=UTF-8,<svg width='1px' height='1px' xmlns='http://www.w3.org/2000/svg'><rect width='100%' height='100%' style='fill:rgba(0, 54, 255, 0.13);'/></svg>");
  --input-focus-border-color: Highlight;
  --input-focus-outline: 1px solid Canvas;
  --input-unfocused-border-color: transparent;
  --input-disabled-border-color: transparent;
  --input-hover-border-color: black;
  --link-outline: none;
}

@media screen and (forced-colors: active) {
  :root {
    --input-focus-border-color: CanvasText;
    --input-unfocused-border-color: ActiveText;
    --input-disabled-border-color: GrayText;
    --input-hover-border-color: Highlight;
    --link-outline: 1.5px solid LinkText;
    --hcm-highligh-filter: invert(100%);
  }
  .annotationLayer .textWidgetAnnotation :is(input, textarea):required,
  .annotationLayer .choiceWidgetAnnotation select:required,
  .annotationLayer
    .buttonWidgetAnnotation:is(.checkBox, .radioButton)
    input:required {
    outline: 1.5px solid selectedItem;
  }

  .annotationLayer .linkAnnotation:hover {
    backdrop-filter: var(--hcm-highligh-filter);
  }

  .annotationLayer .linkAnnotation > a:hover {
    opacity: 0 !important;
    background: none !important;
    box-shadow: none;
  }

  .annotationLayer .popupAnnotation .popup {
    outline: calc(1.5px * var(--scale-factor)) solid CanvasText !important;
    background-color: ButtonFace !important;
    color: ButtonText !important;
  }

  .annotationLayer .highlightArea:hover::after {
    position: absolute;
    top: 0;
    left: 0;
    width: 100%;
    height: 100%;
    backdrop-filter: var(--hcm-highligh-filter);
    content: "";
    pointer-events: none;
  }

  .annotationLayer .popupAnnotation.focused .popup {
    outline: calc(3px * var(--scale-factor)) solid Highlight !important;
  }
}

.annotationLayer {
  position: absolute;
  top: 0;
  left: 0;
  pointer-events: none;
  transform-origin: 0 0;
  z-index: 3;
}

.annotationLayer[data-main-rotation="90"] .norotate {
  transform: rotate(270deg) translateX(-100%);
}
.annotationLayer[data-main-rotation="180"] .norotate {
  transform: rotate(180deg) translate(-100%, -100%);
}
.annotationLayer[data-main-rotation="270"] .norotate {
  transform: rotate(90deg) translateY(-100%);
}

.annotationLayer canvas {
  position: absolute;
  width: 100%;
  height: 100%;
  pointer-events: none;
}

.annotationLayer section {
  position: absolute;
  text-align: initial;
  pointer-events: auto;
  box-sizing: border-box;
  transform-origin: 0 0;
}

.annotationLayer .linkAnnotation {
  outline: var(--link-outline);
}

.annotationLayer :is(.linkAnnotation, .buttonWidgetAnnotation.pushButton) > a {
  position: absolute;
  font-size: 1em;
  top: 0;
  left: 0;
  width: 100%;
  height: 100%;
}

.annotationLayer
  :is(.linkAnnotation, .buttonWidgetAnnotation.pushButton):not(.hasBorder)
  > a:hover {
  opacity: 0.2;
  background-color: rgb(255 255 0);
  box-shadow: 0 2px 10px rgb(255 255 0);
}

.annotationLayer .linkAnnotation.hasBorder:hover {
  background-color: rgb(255 255 0 / 0.2);
}

.annotationLayer .hasBorder {
  background-size: 100% 100%;
}

.annotationLayer .textAnnotation img {
  position: absolute;
  cursor: pointer;
  width: 100%;
  height: 100%;
  top: 0;
  left: 0;
}

.annotationLayer .textWidgetAnnotation :is(input, textarea),
.annotationLayer .choiceWidgetAnnotation select,
.annotationLayer .buttonWidgetAnnotation:is(.checkBox, .radioButton) input {
  background-image: var(--annotation-unfocused-field-background);
  border: 2px solid var(--input-unfocused-border-color);
  box-sizing: border-box;
  font: calc(9px * var(--scale-factor)) sans-serif;
  height: 100%;
  margin: 0;
  vertical-align: top;
  width: 100%;
}

.annotationLayer .textWidgetAnnotation :is(input, textarea):required,
.annotationLayer .choiceWidgetAnnotation select:required,
.annotationLayer
  .buttonWidgetAnnotation:is(.checkBox, .radioButton)
  input:required {
  outline: 1.5px solid red;
}

.annotationLayer .choiceWidgetAnnotation select option {
  padding: 0;
}

.annotationLayer .buttonWidgetAnnotation.radioButton input {
  border-radius: 50%;
}

.annotationLayer .textWidgetAnnotation textarea {
  resize: none;
}

.annotationLayer .textWidgetAnnotation :is(input, textarea)[disabled],
.annotationLayer .choiceWidgetAnnotation select[disabled],
.annotationLayer
  .buttonWidgetAnnotation:is(.checkBox, .radioButton)
  input[disabled] {
  background: none;
  border: 2px solid var(--input-disabled-border-color);
  cursor: not-allowed;
}

.annotationLayer .textWidgetAnnotation :is(input, textarea):hover,
.annotationLayer .choiceWidgetAnnotation select:hover,
.annotationLayer
  .buttonWidgetAnnotation:is(.checkBox, .radioButton)
  input:hover {
  border: 2px solid var(--input-hover-border-color);
}
.annotationLayer .textWidgetAnnotation :is(input, textarea):hover,
.annotationLayer .choiceWidgetAnnotation select:hover,
.annotationLayer .buttonWidgetAnnotation.checkBox input:hover {
  border-radius: 2px;
}

.annotationLayer .textWidgetAnnotation :is(input, textarea):focus,
.annotationLayer .choiceWidgetAnnotation select:focus {
  background: none;
  border: 2px solid var(--input-focus-border-color);
  border-radius: 2px;
  outline: var(--input-focus-outline);
}

.annotationLayer .buttonWidgetAnnotation:is(.checkBox, .radioButton) :focus {
  background-image: none;
  background-color: transparent;
}

.annotationLayer .buttonWidgetAnnotation.checkBox :focus {
  border: 2px solid var(--input-focus-border-color);
  border-radius: 2px;
  outline: var(--input-focus-outline);
}

.annotationLayer .buttonWidgetAnnotation.radioButton :focus {
  border: 2px solid var(--input-focus-border-color);
  outline: var(--input-focus-outline);
}

.annotationLayer .buttonWidgetAnnotation.checkBox input:checked::before,
.annotationLayer .buttonWidgetAnnotation.checkBox input:checked::after,
.annotationLayer .buttonWidgetAnnotation.radioButton input:checked::before {
  background-color: CanvasText;
  content: "";
  display: block;
  position: absolute;
}

.annotationLayer .buttonWidgetAnnotation.checkBox input:checked::before,
.annotationLayer .buttonWidgetAnnotation.checkBox input:checked::after {
  height: 80%;
  left: 45%;
  width: 1px;
}

.annotationLayer .buttonWidgetAnnotation.checkBox input:checked::before {
  transform: rotate(45deg);
}

.annotationLayer .buttonWidgetAnnotation.checkBox input:checked::after {
  transform: rotate(-45deg);
}

.annotationLayer .buttonWidgetAnnotation.radioButton input:checked::before {
  border-radius: 50%;
  height: 50%;
  left: 30%;
  top: 20%;
  width: 50%;
}

.annotationLayer .textWidgetAnnotation input.comb {
  font-family: monospace;
  padding-left: 2px;
  padding-right: 0;
}

.annotationLayer .textWidgetAnnotation input.comb:focus {
  /*
   * Letter spacing is placed on the right side of each character. Hence, the
   * letter spacing of the last character may be placed outside the visible
   * area, causing horizontal scrolling. We avoid this by extending the width
   * when the element has focus and revert this when it loses focus.
   */
  width: 103%;
}

.annotationLayer .buttonWidgetAnnotation:is(.checkBox, .radioButton) input {
  appearance: none;
}

.annotationLayer .fileAttachmentAnnotation .popupTriggerArea {
  height: 100%;
  width: 100%;
}

.annotationLayer .popupAnnotation {
  position: absolute;
  font-size: calc(9px * var(--scale-factor));
  pointer-events: none;
  width: max-content;
  max-width: 45%;
  height: auto;
}

.annotationLayer .popup {
  background-color: rgb(255 255 153);
  box-shadow: 0 calc(2px * var(--scale-factor)) calc(5px * var(--scale-factor))
    rgb(136 136 136);
  border-radius: calc(2px * var(--scale-factor));
  outline: 1.5px solid rgb(255 255 74);
  padding: calc(6px * var(--scale-factor));
  cursor: pointer;
  font: message-box;
  white-space: normal;
  word-wrap: break-word;
  pointer-events: auto;
}

.annotationLayer .popupAnnotation.focused .popup {
  outline-width: 3px;
}

.annotationLayer .popup * {
  font-size: calc(9px * var(--scale-factor));
}

.annotationLayer .popup > .header {
  display: inline-block;
}

.annotationLayer .popup > .header h1 {
  display: inline;
}

.annotationLayer .popup > .header .popupDate {
  display: inline-block;
  margin-left: calc(5px * var(--scale-factor));
  width: fit-content;
}

.annotationLayer .popupContent {
  border-top: 1px solid rgb(51 51 51);
  margin-top: calc(2px * var(--scale-factor));
  padding-top: calc(2px * var(--scale-factor));
}

.annotationLayer .richText > * {
  white-space: pre-wrap;
  font-size: calc(9px * var(--scale-factor));
}

.annotationLayer .popupTriggerArea {
  cursor: pointer;
}

.annotationLayer section svg {
  position: absolute;
  width: 100%;
  height: 100%;
  top: 0;
  left: 0;
}

.annotationLayer .annotationTextContent {
  position: absolute;
  width: 100%;
  height: 100%;
  opacity: 0;
  color: transparent;
  user-select: none;
  pointer-events: none;
}

.annotationLayer .annotationTextContent span {
  width: 100%;
  display: inline-block;
}

.annotationLayer svg.quadrilateralsContainer {
  contain: strict;
  width: 0;
  height: 0;
  position: absolute;
  top: 0;
  left: 0;
  z-index: -1;
}
`

// Both paths use PDF.js's real text layer. The image sibling must also be
// present in the search document so a CFI resolves in the visible iframe.
const textLayer = async (page, viewport) => {
    const container = document.createElement('div')
    container.classList.add('textLayer')
    await pdfjsLib.renderTextLayer({
        textContentSource: await page.getTextContent(),
        container, viewport,
    }).promise
    return container
}

// Bound both canvas area and its longest edge, including very tall scanned pages.
const resolution = (page, zoom = 1) => {
    const { width, height } = page.getViewport({ scale: 1 })
    const fit = Math.max(innerWidth / width, innerHeight / height)
    return Math.min(fit * devicePixelRatio * zoom,
        Math.sqrt(4_000_000 / (width * height)), 4096 / Math.max(width, height))
}

const renderPage = async (page, getImageBlob, jobs, zoom = 1) => {
    const scale = resolution(page, zoom)
    const viewport = page.getViewport({ scale })
    const canvas = document.createElement('canvas')
    canvas.height = Math.max(1, Math.floor(viewport.height))
    canvas.width = Math.max(1, Math.floor(viewport.width))
    const pixels = canvas.width * canvas.height
    const canvasContext = canvas.getContext('2d')
    const job = page.render({ canvasContext, viewport })
    jobs.add(job)
    let blob
    try {
        await job.promise
        blob = await new Promise(resolve => canvas.toBlob(resolve))
        if (!blob) throw Error('PDF page encoding failed')
    } finally {
        jobs.delete(job)
        canvas.width = canvas.height = 0
    }
    if (getImageBlob) return blob

    const container = await textLayer(page, viewport)
    const div = document.createElement('div')
    div.classList.add('annotationLayer')
    await new pdfjsLib.AnnotationLayer({ page, viewport, div }).render({
        annotations: await page.getAnnotations(),
        linkService: {
            getDestinationHash: dest => JSON.stringify(dest),
            addLinkAttributes: (link, url) => link.href = url,
        },
    })

    const src = URL.createObjectURL(blob)
    const url = URL.createObjectURL(new Blob([`
        <!DOCTYPE html>
        <meta charset="utf-8">
        <style>
        :root {
            --scale-factor: ${scale};
        }
        html, body {
            margin: 0;
            padding: 0;
        }
        ${textLayerBuilderCSS}
        ${annotationLayerBuilderCSS}
        </style>
        <img src="${src}">
        ${container.outerHTML}
        ${div.outerHTML}
    `], { type: 'text/html' }))
    return { url, src, pixels, scale, release() {
        URL.revokeObjectURL(url)
        URL.revokeObjectURL(src)
        page.cleanup()
    } }
}

const createPageResolver = pdf => {
    const pages = new Map()
    const resolve = async href => {
        try {
            const parsed = JSON.parse(href)
            const dest = typeof parsed === 'string'
                ? await pdf.getDestination(parsed) : parsed
            if (!Array.isArray(dest) || !dest.length) return
            const [page] = dest
            const index = Number.isInteger(page) ? page
                : page && typeof page === 'object' ? await pdf.getPageIndex(page) : undefined
            if (Number.isInteger(index) && index >= 0 && index < pdf.numPages) return index
        } catch {
            // A stale outline reference is not a failure to open the PDF itself.
        }
    }
    return href => {
        if (!pages.has(href)) pages.set(href, resolve(href))
        return pages.get(href)
    }
}

const makeTOC = async (outline, resolvePage) => {
    const toc = []
    for (const item of outline ?? []) {
        const href = JSON.stringify(item.dest)
        const index = await resolvePage(href)
        const subitems = await makeTOC(item.items, resolvePage)
        if (index === undefined) toc.push(...subitems)
        else toc.push({ label: item.title, href, subitems: subitems.length ? subitems : null })
    }
    return toc
}

export const makePDF = async file => {
    const input = file.pdfUrl ? {
        url: file.pdfUrl, disableStream: true, disableAutoFetch: true,
        rangeChunkSize: 256 * 1024,
    } : { data: new Uint8Array(await file.arrayBuffer()) }
    const pdf = await pdfjsLib.getDocument({
        ...input, cMapPacked: true,
        cMapUrl: new URL('./src/vendor/pdfjs/cmaps/', document.baseURI).href,
    }).promise

    const book = { rendition: { layout: 'pre-paginated' } }

    const info = (await pdf.getMetadata())?.info
    book.metadata = {
        title: info?.Title,
        author: info?.Author,
    }

    const resolvePage = createPageResolver(pdf)
    book.toc = await makeTOC(await pdf.getOutline(), resolvePage)

    const cache = new Map(), pending = new Map(), pinned = new Map(), jobs = new Set()
    let closed = false, pixels = 0, tail = Promise.resolve()
    // Serialise rasterisation. Scroll jumps must not allocate a canvas for
    // every section concurrently. Search uses only the separate text layer.
    const enqueue = work => {
        const next = tail.then(() => closed ? null : work())
        tail = next.catch(() => {})
        return next
    }
    const trim = except => {
        for (const [id, entry] of cache) {
            if (cache.size <= 8 && pixels <= 12_000_000) break
            if (id === except || pinned.has(id)) continue
            pixels -= entry.pixels
            cache.delete(id)
            entry.release()
        }
    }
    const load = i => {
        if (closed) return null
        const hit = cache.get(i)
        if (hit) {
            cache.delete(i)
            cache.set(i, hit)
            return hit.url
        }
        if (pending.has(i)) return pending.get(i)
        const task = enqueue(async () => {
            const page = await pdf.getPage(i + 1)
            if (closed) return null
            const entry = await renderPage(page, false, jobs)
            if (closed) { entry.release(); return null }
            cache.set(i, entry)
            pixels += entry.pixels
            trim(i)
            return entry.url
        }).catch(error => {
            if (!closed) throw error
            return null
        }).finally(() => pending.delete(i))
        pending.set(i, task)
        return task
    }
    book.closePDF = () => {
        if (closed) return
        closed = true
        for (const job of jobs) job.cancel()
        for (const entry of cache.values()) entry.release()
        cache.clear()
        pinned.clear()
        pdf.destroy().catch(() => {})
    }
    book.sections = Array.from({ length: pdf.numPages }).map((_, i) => ({
        id: i,
        createDocument: async () => {
            const page = await pdf.getPage(i + 1)
            const doc = document.implementation.createHTMLDocument('')
            const layer = await textLayer(page, page.getViewport({ scale: 1 }))
            doc.body.append(doc.createElement('img'), layer)
            return doc
        },
        load: () => load(i),
        retain: () => pinned.set(i, (pinned.get(i) ?? 0) + 1),
        release: () => {
            const count = pinned.get(i) ?? 0
            if (count <= 1) pinned.delete(i)
            else pinned.set(i, count - 1)
            trim()
        },
        sharpen: (doc, zoom) => enqueue(async () => {
            const entry = cache.get(i)
            const img = doc.querySelector('img')
            if (!entry || !img || !doc.defaultView?.frameElement?.isConnected) return
            const page = await pdf.getPage(i + 1)
            const scale = resolution(page, zoom)
            if (closed || scale <= (img.renderedScale ?? entry.scale) * 1.08) return
            const blob = await renderPage(page, true, jobs, zoom)
            if (closed || !doc.defaultView?.frameElement?.isConnected) return
            // Keep CSS pixels and the text layer stable while replacing the bitmap.
            img.width = img.width
            img.height = img.height
            img.renderedScale = scale
            const url = URL.createObjectURL(blob)
            try {
                img.src = url
                await img.decode()
            } finally { URL.revokeObjectURL(url) }
        }).catch(() => {}),
        size: 1000,
    }))
    book.sections[0].pageSpread = 'right'
    // size of a page at scale 1, used to reserve space before it is rendered
    book.getPageSize = async index => {
        const page = await pdf.getPage(index + 1)
        const { width, height } = page.getViewport({ scale: 1 })
        return { width, height }
    }
    book.isExternal = uri => /^\w+:/i.test(uri)
    book.resolveHref = async href => {
        const index = await resolvePage(href)
        if (index !== undefined) return { index }
    }
    book.splitTOCHref = async href => {
        const index = await resolvePage(href)
        return index === undefined ? [] : [index, null]
    }
    book.getTOCFragment = doc => doc.documentElement
    book.getCover = () => enqueue(async () => renderPage(await pdf.getPage(1), true, jobs))
    return book
}
