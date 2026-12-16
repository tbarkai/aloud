import { expect, test } from 'claude-code/testing'

const MENU = {
  plugin: 'read-in-aloud',
  surface: 'desktop',
  component: 'ContextMenu',
} as const

test('selected text is sent to Aloud to read in its window', async ($, on) => {
  const runs: (readonly string[])[] = []
  on('process.run', (_, e) => {
    runs.push(e.argv)

    return { value: { exitCode: 0, stdout: '', stderr: '' } }
  })

  const ui = await $.ui.mount({
    ...MENU,
    props: { selection: { text: 'Tom & Jerry. Second one.' } },
  })
  await ui.press({ key: 'read-in-aloud' })

  // The text is percent-encoded, so its `&` does not end the link's text.
  expect(runs).toEqual([
    [
      'open',
      '-g',
      'aloud://read?reader=shown&text=Tom%20%26%20Jerry.%20Second%20one.',
    ],
  ])
  await ui.unmount()
})

test('the background row asks Aloud to keep its window closed', async ($, on) => {
  const runs: (readonly string[])[] = []
  on('process.run', (_, e) => {
    runs.push(e.argv)

    return { value: { exitCode: 0, stdout: '', stderr: '' } }
  })

  const ui = await $.ui.mount({
    ...MENU,
    props: { selection: { text: 'Hello.' } },
  })
  await ui.press({ key: 'read-in-aloud-background' })

  expect(runs).toEqual([['open', '-g', 'aloud://read?reader=hidden&text=Hello.']])
  await ui.unmount()
})

test('a right-click with nothing selected gets no row', async $ => {
  const ui = await $.ui.mount({ ...MENU, props: {} })

  expect(await ui.find({ type: 'Button' })).toBeUndefined()
  await ui.unmount()
})

test('a selection of only whitespace gets no row', async $ => {
  const ui = await $.ui.mount({ ...MENU, props: { selection: { text: ' \n\t' } } })

  expect(await ui.find({ type: 'Button' })).toBeUndefined()
  await ui.unmount()
})

test('a failed hand-off to Aloud is shown to the person', async ($, on) => {
  const toasts: string[] = []
  on('ui.toast', (_, e) => {
    toasts.push(e.text)

    return { value: undefined }
  })
  on('process.run', () => ({
    value: { exitCode: 1, stdout: '', stderr: 'Unable to find application' },
  }))

  const ui = await $.ui.mount({
    ...MENU,
    props: { selection: { text: 'Some text.' } },
  })
  await ui.press({ key: 'read-in-aloud' })

  expect(toasts).toEqual(["Couldn't send the text to Aloud."])
  await ui.unmount()
})
