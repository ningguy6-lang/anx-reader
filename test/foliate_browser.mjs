import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { existsSync } from 'node:fs'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { once } from 'node:events'

const chrome = process.env.CHROME_PATH ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
const source = new URL('../assets/foliate-js/src/', import.meta.url)

// Each test runs in an isolated, disposable profile. Serve only the reader and its local rendering fixture.
export function browserTest(name, exercise, options = {}) {
  test(name, { skip: !existsSync(chrome) }, async () => {
    const dir = await mkdtemp(join(tmpdir(), 'anx-read-test-'))
    const server = createServer()
    let browser, timer
    try {
      const html = '<!doctype html><meta charset="utf-8"><body>' +
        '<div id="footnote-dialog"><main></main></div>' +
        '<script>const report = body => fetch("/result", {method:"POST",body});' +
        'window.onerror = report; window.onunhandledrejection = e => report(String(e.reason));' +
        '(' + exercise.toString() + ')(' + JSON.stringify(options) + ').then(()=>report("PASS"),e=>report(String(e)+" "+e.stack))</script>'
      const result = new Promise((resolve, reject) => {
        timer = setTimeout(() => reject(Error('Browser test timeout')), 35000)
        server.on('result', resolve)
      })
      server.on('request', async (req, res) => {
        if (req.url === '/ledger') {
          let body = ''
          for await (const chunk of req) body += chunk
          const data = JSON.parse(body)
          if (process.env.ANX_READING_FIXTURES === '1' && ['a','b','mixed'].includes(data.fixture)) {
            if(data.fixture==='mixed') {
              await writeFile(new URL('../.fvm/mixed.pdf',import.meta.url),data.pdf)
              delete data.pdf
            }
            await writeFile(new URL('../.fvm/ranges-'+data.fixture+'.json',import.meta.url),JSON.stringify(data))
          } else console.log(name, body)
          res.end()
          return
        }
        if (req.url === '/result') {
          let body = ''
          for await (const chunk of req) body += chunk
          res.end()
          server.emit('result', body)
          return
        }
        if (req.url === '/test/page-turn-rendering.html') {
          res.setHeader('Content-Type', 'text/html; charset=utf-8')
          res.end(await readFile(new URL('../test/page-turn-rendering.html', source)))
          return
        }
        if (/^\/src\/(?:\w+\/)*[\w.-]+\.(js|bcmap)$/.test(req.url)) {
          try {
            const file = process.env.ANX_TEST_BUNDLE === '1' && req.url === '/src/book.js'
              ? '../dist/bundle.js' : req.url.slice(5)
            if (req.url.endsWith('.bcmap')) console.log('loaded',file)
            const js = await readFile(new URL(file, source))
            res.setHeader('Content-Type', req.url.endsWith('.bcmap') ? 'application/octet-stream' : 'text/javascript; charset=utf-8')
            res.end(js)
          } catch { res.writeHead(404).end() }
          return
        }
        res.setHeader('Content-Type', 'text/html; charset=utf-8')
        res.end(req.url === '/' ? html : '')
      })
      await new Promise(resolve => server.listen(0, '127.0.0.1', resolve))
      browser = spawn(chrome, [
        '--headless', '--no-first-run', '--disable-background-networking',
        '--disable-default-apps','--disable-sync','--disable-extensions',
        '--disable-component-update', '--user-data-dir=' + join(dir, 'profile'),
        'http://127.0.0.1:' + server.address().port,
      ], {stdio:'ignore'})
      assert.equal(await result, 'PASS')
    } finally {
      clearTimeout(timer)
      if (browser && browser.exitCode === null) {
        const exited = once(browser, 'exit')
        browser.kill()
        await exited
      }
      server.close()
      await rm(dir, {recursive:true, force:true, maxRetries:3})
    }
  })
}
