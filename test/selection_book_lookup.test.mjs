import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'
import vm from 'node:vm'

const path = new URL('../assets/foliate-js/src/', import.meta.url)
const script = await readFile(new URL('translation.js', path), 'utf8')
const source = await readFile(new URL('book.js', path), 'utf8')

function setup(chapters, current) {
  const visited = []
  const sections = chapters.map((lines, i) => ({
    async createDocument() {
      visited.push(i)
      if (lines === null) throw Error('no text layer')
      const children = lines.map(textContent => ({textContent, localName: 'p'}))
      return {body: {children, querySelectorAll: () => children}}
    }
  }))
  const view = {book: {sections}, lastLocation: {section: {current}}}
  const window = {reader: {view}}
  vm.runInNewContext(script, {window})
  return {visited, view, lookup: window.findTranslationExamples}
}

test('visits the current book near the open chapter, without navigating', async () => {
  const {lookup, visited, view} = setup([
    ['too far'], ['bank of a river'], ['bank of a river', 'on the bank'],
    ['bank at sunset', 'bank in spring'], ['not needed']
  ], 2)
  const examples = await lookup('bank', 'on the bank')
  assert.deepEqual([...examples], ['bank of a river', 'bank at sunset', 'bank in spring'])
  assert.deepEqual(visited, [2, 1, 3])
  assert.equal(view.lastLocation.section.current, 2)
})

test('treats punctuation literally and bounds example length and chapter reads', async () => {
  const chapters = Array(100).fill(['unrelated'])
  chapters[0] = null
  chapters[2] = ['x'.repeat(5000) + 'a.b' + 'y'.repeat(5000), 'axb']
  const {lookup, visited} = setup(chapters, 0)
  assert.equal((await lookup('other', 'a.b')).length, 0)
  assert.equal(visited.length, 0)
  const results = await lookup('a.b', 'a.b')
  assert.equal(results.length, 1)
  assert(results[0].includes('a.b'))
  assert(results[0].length <= 160)
  assert.equal(visited.length, 32)
})

test('whole paragraphs use adjacent paragraphs, with a bounded window', () => {
  const context = source.slice(source.indexOf('const CONTEXT_WINDOW_CHARS'),
    source.indexOf('const isWordChar'))
  const getContext = vm.runInNewContext(context + '\nbuildRangeContextText')
  const sibling = textContent => ({textContent, matches: () => true})
  const block = {
    previousElementSibling: sibling('A'.repeat(500) + 'before'),
    nextElementSibling: sibling('after' + 'B'.repeat(500))
  }
  const text = 'A whole paragraph.'
  const node = {textContent: text, parentElement: {closest: () => block}}
  const result = getContext({startContainer: node, endContainer: node,
    startOffset: 0, endOffset: text.length, toString: () => text})
  assert(result.includes('before'))
  assert(result.includes('after'))
  assert(result.length <= 600)
})
