type Theme = 'system' | 'light' | 'dark'
type Folder = 'project' | 'export'
type Command = 'new' | 'open' | 'save' | 'saveAs' | 'import' | 'settings' | 'mix' | 'stems' | 'video'
type OutputFormat = 'wav' | 'webm' | 'mp4' | 'stems'
interface ExportDestination { path: string; fileName: string; folderPath: string; isDirectory: boolean }
interface AudioChunk { id: string; channel: number; offset: number; data: ArrayBuffer }
interface Desk {
  mac: boolean
  setTheme(mode: Theme): Promise<boolean>
  onDark(callback: (dark: boolean) => void): () => void
  onCommand(callback: (command: Command) => void): () => void
  directories(): Promise<Record<Folder, string>>
  chooseDirectory(kind: Folder, reset: boolean): Promise<string>
  beginExport(format: OutputFormat, name: string): Promise<ExportDestination | null>
  writeOutput(data: ArrayBuffer, stem?: string): Promise<void>
  endExport(success: boolean): Promise<number | null>
  dismissExport(): Promise<void>
  openPath(filePath: string): Promise<void>
  showItemInFolder(filePath: string): Promise<void>
  newProject(): Promise<void>
  beginSave(name: string, manifest: string, asCopy: boolean): Promise<boolean>
  appendAudio(chunk: AudioChunk): Promise<void>
  openProject(): Promise<string | null>
  readAudio(): Promise<AudioChunk | null>
  finishProject(success: boolean): Promise<void>
}
interface Window { desk: Desk }
