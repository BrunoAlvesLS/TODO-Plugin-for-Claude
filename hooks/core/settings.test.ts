import { expect, test } from 'claude-code/testing'

import { PLUGIN_SETTINGS_URL, settingsOpenCommand } from './settings'

const file = 'C:\\Users\\a b\\.claude\\todo-pane\\alerts.json'

test('without a Settings tab the button opens alerts.json', () => {
  for (const surface of ['terminal', 'vscode', 'mobile', undefined]) {
    expect(settingsOpenCommand(surface, file)).toEqual(['rundll32', 'shell32.dll,OpenAs_RunDLL', file])
  }
})

test('the Settings tab link is an own-origin https settings path ending in settings', () => {
  const url = new URL(PLUGIN_SETTINGS_URL)
  expect(url.protocol).toBe('https:')
  expect(url.host).toBe('claude.ai')
  const segments = url.pathname.split('/').filter(s => s !== '')
  expect(segments[0]).toBe('settings')
  expect(segments[segments.length - 1]).toBe('settings')
  expect(/[%; ]/.test(url.pathname) || url.pathname.includes(String.fromCharCode(47, 47))).toBe(false)
})
