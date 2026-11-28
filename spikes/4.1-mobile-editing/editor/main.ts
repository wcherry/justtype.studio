/**
 * Spike — Phase 4.1, path B. The editor a WKWebView would host.
 *
 * The point of this path is that there is one editor and one position model
 * for every client: this is the same TipTap the browser runs, so a document
 * cannot come back different and a position cannot mean something else.
 *
 * The bridge is deliberately small. Swift sends a document in and gets
 * documents and selections out; nothing about the manuscript lives in here.
 */
import { Editor } from '@tiptap/core'
import StarterKit from '@tiptap/starter-kit'
import Underline from '@tiptap/extension-underline'
import { Extension } from '@tiptap/core'
import { Plugin, PluginKey, TextSelection } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'
// The web app's own, so focus and typewriter behave the same on every device,
// and a suggestion lands in the text by the same rules.
import { FocusMode } from '../../../web/src/editor/focusMode'
import { TypewriterScrolling } from '../../../web/src/editor/typewriter'
import { applySuggestion, snapshot } from '../../../web/src/editor/assist'
import type { AssistRange } from '../../../web/src/editor/assist'

type Outbound =
  | { kind: 'ready' }
  | { kind: 'change'; doc: unknown; words: number }
  | { kind: 'selection'; from: number; to: number; marks: string[]; quote: string }
  /** Reader mode: which page of how many, for the progress dots. */
  | { kind: 'pages'; page: number; pages: number }
  /** A key the app acts on, pressed while the page has the keyboard. */
  | { kind: 'key'; key: 'room' | 'escape' | 'find' }

declare global {
  interface Window {
    justtype: {
      load: (doc: unknown) => void
      toggle: (mark: string) => void
      blocks: () => { id: number; type: string; from: number; to: number; text: string }[]
      /** Reading rather than writing: no caret, no keyboard, still selectable. */
      setEditable: (editable: boolean) => void
      setTypography: (style: {
        size?: number
        family?: string
        leading?: number
        paged?: boolean
      }) => void
      turn: (by: number) => void
      /** Dim all but the paragraph being written; hold the caret at one height. */
      setOptions: (options: { focus?: boolean; typewriter?: boolean; room?: boolean }) => void
      /** Selects a range and brings it into view. */
      select: (from: number, to: number) => void
      /** Selects the first place these words appear, ignoring case. False if nowhere. */
      selectText: (query: string) => boolean
      /**
       * Selects the next place these words appear after the selection, or the
       * one before it, going round at the ends. Which of how many, or null.
       */
      findNext: (query: string, backwards: boolean) => { index: number; count: number } | null
      /** What the assistant is handed: the passage, and the scene either side. */
      snapshot: () => ReturnType<typeof snapshot>
      /** Puts a suggestion in as one undoable step; a reason when it cannot. */
      apply: (range: AssistRange, text: string, continuing: boolean) => string | null
    }
    webkit?: { messageHandlers?: { justtype?: { postMessage: (m: unknown) => void } } }
    /** Set by the harness when this runs in a browser rather than in the app. */
    __sent?: Outbound[]
  }
}

function send(message: Outbound) {
  const handler = window.webkit?.messageHandlers?.justtype
  if (handler) handler.postMessage(message)
  else (window.__sent ??= []).push(message)
}

/**
 * The match find is on, marked so it shows while the search field keeps the
 * keyboard — a selection in a page without focus is not drawn. Gone as soon
 * as the text changes, or find moves on.
 */
const findKey = new PluginKey<{ from: number; to: number } | null>('findMatch')
const FindMatch = Extension.create({
  name: 'findMatch',
  addProseMirrorPlugins() {
    return [
      new Plugin({
        key: findKey,
        state: {
          init: () => null,
          apply(tr, value) {
            const meta = tr.getMeta(findKey)
            if (meta !== undefined) return meta
            return tr.docChanged ? null : value
          },
        },
        props: {
          decorations(state) {
            const match = findKey.getState(state)
            if (!match) return DecorationSet.empty
            return DecorationSet.create(state.doc, [
              Decoration.inline(match.from, match.to, { class: 'find-match' }),
            ])
          },
        },
      }),
    ]
  },
})

const editor = new Editor({
  element: document.querySelector('#editor')!,
  extensions: [StarterKit, Underline, FocusMode, TypewriterScrolling, FindMatch],
  content: { type: 'doc', content: [{ type: 'paragraph' }] },
  onUpdate({ editor }) {
    send({
      kind: 'change',
      doc: editor.getJSON(),
      words: editor.state.doc.textBetween(0, editor.state.doc.content.size, ' ').split(/\s+/)
        .filter(Boolean).length,
    })
    // Toggling a mark changes the document without moving the selection, so
    // the toolbar would stay unlit until the writer tapped somewhere else.
    sendSelection(editor)
  },
  onSelectionUpdate({ editor }) {
    sendSelection(editor)
  },
})

function sendSelection(editor: Editor) {
  const { from, to } = editor.state.selection
  send({
    kind: 'selection',
    from,
    to,
    // The words themselves, so a comment can quote what was selected without
    // the phone having to work out what lies between two positions.
    quote: from === to ? '' : editor.state.doc.textBetween(from, to, ' '),
    marks: ['bold', 'italic', 'underline', 'strike', 'code']
      .filter((m) => editor.isActive(m))
      .concat(editor.isActive('heading', { level: 2 }) ? ['h2'] : [])
      .concat(editor.isActive('blockquote') ? ['quote'] : [])
      .concat(editor.isActive('bulletList') ? ['bullet'] : []),
  })
}

window.justtype = {
  load: (doc) => {
    // `addToHistory: false` is the important part. Loading a scene is not an
    // edit, and leaving it on the undo stack means the first undo empties the
    // document — which autosave would then dutifully persist.
    editor
      .chain()
      .setMeta('addToHistory', false)
      .setContent(doc as never, false)
      // Start at the top. Setting content leaves the selection at the end of
      // the document, and the browser scrolls to wherever the selection is,
      // silently hiding the first paragraph of every scene a writer opens.
      .setTextSelection(0)
      .run()
    window.scrollTo(0, 0)
    const element = document.querySelector('.ProseMirror') as HTMLElement | null
    if (element) {
      element.scrollTop = 0
      element.scrollLeft = 0
    }
  },
  toggle: (mark) => {
    const chain = editor.chain().focus()
    switch (mark) {
      case 'bold': chain.toggleBold().run(); break
      case 'italic': chain.toggleItalic().run(); break
      case 'underline': chain.toggleUnderline().run(); break
      case 'strike': chain.toggleStrike().run(); break
      case 'h2': chain.toggleHeading({ level: 2 }).run(); break
      case 'quote': chain.toggleBlockquote().run(); break
      case 'bullet': chain.toggleBulletList().run(); break
      // A phone has no ⌘Z, and the shake gesture is a gamble with somebody's
      // paragraph. These are the buttons instead.
      case 'undo': chain.undo().run(); break
      case 'redo': chain.redo().run(); break
    }
  },
  // `false`: switching the caret on is not an edit. Left to its default,
  // TipTap reports one, and every scene opened was saved straight back.
  setEditable: (editable) => editor.setEditable(editable, false),

  setOptions: ({ focus, typewriter, room }) => {
    const option = (name: string, enabled: boolean | undefined) => {
      const extension = editor.extensionManager.extensions.find((e) => e.name === name)
      if (extension && enabled !== undefined) extension.options.enabled = enabled
    }
    option('focusMode', focus)
    option('typewriterScrolling', typewriter)
    if (room !== undefined) document.body.classList.toggle('room', room)
    // Both read their option when the view next updates; this is that update.
    editor.view.dispatch(editor.state.tr)
  },

  select: (from, to) => {
    const size = editor.state.doc.content.size
    const clamp = (n: number) => Math.max(0, Math.min(n, size))
    editor.chain().focus().setTextSelection({ from: clamp(from), to: clamp(to) }).scrollIntoView().run()
  },

  selectText: (query) => {
    const [first] = matches(query)
    if (!first) return false
    window.justtype.select(first.from, first.to)
    return true
  },

  findNext: (query, backwards) => {
    const all = matches(query)
    if (all.length === 0) return null
    const { from, to } = editor.state.selection
    let index = backwards
      ? all.map((m) => m.from < from).lastIndexOf(true)
      : all.findIndex((m) => m.from >= to && !(m.from === from && m.to === to))
    // Round at the ends, as find does everywhere else.
    if (index < 0) index = backwards ? all.length - 1 : 0
    // Selected and marked, but without taking the keyboard: the writer is
    // still in the search field, and a second Return there must find again
    // rather than break the paragraph.
    const match = all[index]
    editor.view.dispatch(
      editor.state.tr
        .setSelection(TextSelection.create(editor.state.doc, match.from, match.to))
        .setMeta(findKey, match)
        .scrollIntoView(),
    )
    return { index, count: all.length }
  },

  snapshot: () => snapshot(editor as never),

  apply: (range, text, continuing) => applySuggestion(editor as never, range, text, { continuing }),

  /**
   * Reading is not writing. The controls are the ones a reader reaches for —
   * size, face, leading — and paging, which is columns the width of the screen
   * with snapping, because a novel read in portrait on a phone is a stack of
   * pages rather than a scroll.
   */
  setTypography: ({ size, family, leading, paged }) => {
    const root = document.documentElement
    if (size) root.style.setProperty('--prose-size', `${size}px`)
    if (family) root.style.setProperty('--prose-family', family)
    if (leading) root.style.setProperty('--prose-leading', String(leading))
    if (paged !== undefined) {
      document.body.classList.toggle('paged', paged)
      reportPages()
    }
  },

  /** Next page, or the one before. Ignored when not paged. */
  turn: (by) => {
    const element = document.querySelector('.ProseMirror') as HTMLElement | null
    if (!element || !document.body.classList.contains('paged')) return
    element.scrollBy({ left: by * element.clientWidth, behavior: 'smooth' })
    window.setTimeout(reportPages, 350)
  },

  /**
   * The same shape `DocNode.blocks()` computes in Swift, straight from
   * ProseMirror. The spike's contract check: if these two ever disagree, a
   * comment anchored on a phone lands on the wrong words in a browser.
   */
  blocks: () => {
    const out: { id: number; type: string; from: number; to: number; text: string }[] = []
    editor.state.doc.forEach((node, offset, index) => {
      const isLeaf = node.type.name === 'horizontalRule' || node.isLeaf
      out.push({
        id: index,
        type: node.type.name,
        from: isLeaf ? offset : offset + 1,
        to: isLeaf ? offset + 1 : offset + 1 + node.content.size,
        text: node.textBetween(0, node.content.size, '\n'),
      })
    })
    return out
  },
}

/**
 * Every place the words appear, in order, ignoring case. Block by block, so a
 * match never spans the gap between two paragraphs, and the positions are
 * ProseMirror's rather than a string's.
 */
function matches(query: string): { from: number; to: number }[] {
  const wanted = query.trim().toLowerCase()
  if (!wanted) return []
  const out: { from: number; to: number }[] = []
  editor.state.doc.descendants((node, pos) => {
    if (!node.isTextblock) return true
    const text = node.textBetween(0, node.content.size, undefined, '\ufffc').toLowerCase()
    for (let at = text.indexOf(wanted); at >= 0; at = text.indexOf(wanted, at + wanted.length)) {
      out.push({ from: pos + 1 + at, to: pos + 1 + at + wanted.length })
    }
    return false
  })
  return out
}

function reportPages() {
  const element = document.querySelector('.ProseMirror') as HTMLElement | null
  if (!element || !document.body.classList.contains('paged')) return
  const width = element.clientWidth || 1
  send({
    kind: 'pages',
    page: Math.round(element.scrollLeft / width) + 1,
    pages: Math.max(1, Math.ceil(element.scrollWidth / width)),
  })
}

// The app's own keys for the writing room. Caught here because a focused web
// view keeps the keyboard to itself; the app's shortcuts never hear them.
document.addEventListener('keydown', (event) => {
  const mod = event.metaKey || event.ctrlKey
  if (mod && event.shiftKey && event.key.toLowerCase() === 'f') {
    event.preventDefault()
    send({ kind: 'key', key: 'room' })
  } else if (mod && !event.shiftKey && event.key.toLowerCase() === 'f') {
    // Find in the book, as on the web, rather than the browser's own find.
    event.preventDefault()
    send({ kind: 'key', key: 'find' })
  } else if (event.key === 'Escape') {
    send({ kind: 'key', key: 'escape' })
  }
})

window.addEventListener('resize', reportPages)
document.addEventListener('scroll', reportPages, { capture: true, passive: true })

send({ kind: 'ready' })
