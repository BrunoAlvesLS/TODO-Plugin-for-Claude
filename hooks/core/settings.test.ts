import { expect, test } from 'claude-code/testing'

import { pluginIdFromRoot, pluginSettingsUrl, settingsOpenCommand } from './settings'

const file = 'C:\\Users\\a b\\.claude\\todo-pane\\alerts.json'

test('without a Settings tab the button opens alerts.json', () => {
  for (const surface of ['terminal', 'vscode', 'mobile', undefined]) {
    expect(settingsOpenCommand(surface, file)).toEqual(['rundll32', 'shell32.dll,OpenAs_RunDLL', file])
  }
})

test('the Settings link uses the id of the installed copy, not a fixed one', () => {
  const a = 'C:\\Users\\a\\AppData\\Local\\Claude-Data\\x\\rpm\\e809\\1c52\\plugin_012sD9ZNJeM22bJtC15hKLhB'
  const b = 'C:/Users/b/AppData/Local/Claude-Data/x/rpm/e809/9f00/plugin_01AbCdEfGhIjKlMnOpQrStUv/'
  expect(pluginIdFromRoot(a)).toBe('plugin_012sD9ZNJeM22bJtC15hKLhB')
  expect(pluginSettingsUrl(b)).toBe('https://claude.ai/settings/customize-plugins/yours/id/plugin_01AbCdEfGhIjKlMnOpQrStUv/settings')
})

test('a copy loaded from a local folder links to the plugins list', () => {
  for (const root of ['C:\\Users\\a\\.claude\\dev-mods\\634ada71\\todo-pane', '', undefined]) {
    expect(pluginIdFromRoot(root)).toBe(undefined)
    expect(pluginSettingsUrl(root)).toBe('https://claude.ai/settings/customize-plugins')
  }
})

test('the Settings link is an own-origin https settings path', () => {
  const url = new URL(pluginSettingsUrl('C:\\x\\plugin_01AbC'))
  expect(url.protocol).toBe('https:')
  expect(url.host).toBe('claude.ai')
  const segments = url.pathname.split('/').filter(s => s !== '')
  expect(segments[0]).toBe('settings')
  expect(segments[segments.length - 1]).toBe('settings')
  expect(/[%; ]/.test(url.pathname) || url.pathname.includes(String.fromCharCode(47, 47))).toBe(false)
})
