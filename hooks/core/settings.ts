/**
 * The plugin's Settings tab in the desktop app. An own-origin https link is handled inside the app (the Settings dialog
 * over the current layout); a claude:// link would reload the main window and replace the leftmost split column.
 */
const PLUGINS_SETTINGS_URL = 'https://claude.ai/settings/customize-plugins'

export const SETTINGS_MANUAL_PATH = 'Settings > Plugins > To-Do List > Settings'

/**
 * The installed copy's id, from its folder: the app installs each copy (library or ZIP upload) under a folder named
 * after its id, e.g. ...\rpm\<org>\<account>\plugin_012sD9ZNJeM22bJtC15hKLhB. Every copy has its own id, so a fixed one
 * only works for the person who uploaded it.
 */
export const pluginIdFromRoot = (root: string | undefined): string | undefined => {
  const last = String(root ?? '')
    .split(/[\\/]+/)
    .filter(s => s !== '')
    .pop()
  return last && /^plugin_[A-Za-z0-9]+$/.test(last) ? last : undefined
}

/** This copy's Settings tab, or the plugins list when the copy has no id (loaded from a local folder). */
export const pluginSettingsUrl = (root: string | undefined): string => {
  const id = pluginIdFromRoot(root)
  return id ? `${PLUGINS_SETTINGS_URL}/yours/id/${id}/settings` : PLUGINS_SETTINGS_URL
}

/** Command the pane's Settings button runs where there is no Settings tab to link to: open alerts.json. */
export const settingsOpenCommand = (_surface: string | undefined, settingsPath: string): string[] => [
  'rundll32',
  'shell32.dll,OpenAs_RunDLL',
  settingsPath,
]
