export type Row = { id: string; who: string; text: string }
export type Quota = { acct: string; left7d: number | null; reset7d: string; used5h: number | null; reset5h: string; isBlocked: boolean }
export type Palette = 'light' | 'dark'
export type Board = {
  user: Row[]
  overdue: Row[]
  upcoming: Row[]
  due: Row[]
  quota: Quota[]
  // null: BOARD_PANEL_QUOTA is unset or its file is not there yet.
  quotaText: string | null
  at: string
  error: string | null
  // Today's daily-thread draft (the coordinator writes it), shown on workdays from 10:30 local; null outside that window.
  thread: string | null
}

declare module 'claude-code' {
  interface PluginState {
    'board-panel': { board: Board; palette: Palette; collapsed: string[] }
  }
}
