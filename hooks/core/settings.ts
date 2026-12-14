/**
 * The plugin's Settings tab in the desktop app. The id is this plugin's id in the org plugin library.
 * An own-origin https link is handled inside the app (the Settings dialog over the current layout); a claude:// link
 * would reload the main window and replace the leftmost split column.
 */
export const PLUGIN_SETTINGS_URL = 'https://claude.ai/settings/customize-plugins/yours/id/plugin_012sD9ZNJeM22bJtC15hKLhB/settings'

export const SETTINGS_MANUAL_PATH = 'Settings > Plugins > To-Do List > Settings'

/** Command the pane's Settings button runs where there is no Settings tab to link to: open alerts.json. */
export const settingsOpenCommand = (_surface: string | undefined, settingsPath: string): string[] => [
  'rundll32',
  'shell32.dll,OpenAs_RunDLL',
  settingsPath,
]
