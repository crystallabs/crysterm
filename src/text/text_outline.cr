module Crysterm
  # The heading outline of a `TextDocument`: the input both TOC renderers read
  # — the inline `TextToc` frame and the `Widget::TocView` sidebar. Neither owns
  # it, so a document's contents list is the same fact however it is displayed,
  # and is available headless, with no widget mounted.
  #
  # Anchors are *derived* from the heading text rather than stored, so markdown
  # round-trips need no anchor syntax and no extra block-format state. The rules
  # approximate github.com's, which is not documented anywhere — see `.slug`.
  module TextOutline
    # One heading. `block` is an index into `TextDocument#blocks`, valid for the
    # `revision` the outline was taken at; `anchor` is unique within that
    # outline.
    record Entry,
      level : Int32,
      text : String,
      anchor : String,
      block : Int32

    # A github.com-shaped anchor slug: strip, lowercase, drop everything that
    # is neither alphanumeric nor `-`/`_`, and turn each whitespace character
    # into one `-`.
    #
    # Dropping by "not alphanumeric" is Unicode-aware and so removes punctuation
    # *and* emoji in one rule, where the reference implementations
    # (`../textual/src/textual/_slug.py`) enumerate ASCII punctuation plus a
    # hand-listed set of emoji ranges. Letters outside ASCII are kept, matching
    # the raw `id` github.com emits; percent-encoding is left to whoever writes
    # a URL — `MarkdownExporter#encode_url` does it for link destinations, and
    # doing it here would double-encode.
    #
    # Whitespace maps one-for-one, so `"a  b"` slugs to `"a--b"`, as on
    # github.com. A heading of pure punctuation slugs to `""`.
    def self.slug(text : String) : String
      String.build do |io|
        text.strip.each_char do |c|
          if c.whitespace?
            io << '-'
          elsif c == '-' || c == '_'
            io << c
          elsif c.alphanumeric?
            io << c.downcase
          end
        end
      end
    end

    # Generates slugs unique within one document: a repeat of an already-issued
    # slug gets `-1`, `-2`, … appended, as github.com does for repeated
    # headings, past any that a heading has of its own (`a`, `a-1`, `a`).
    #
    # Uniqueness is inherent to a single outline pass rather than something
    # callers reproduce, which is what keeps anchors stable: `TextDocument#outline`
    # runs one `Slugger` over the whole document and stores the result, so no
    # later lookup ever re-slugs. (Textual's `goto_anchor` re-slugs the entire
    # document on every jump, which is both O(n) per lookup and a second place
    # for the rules to drift.)
    class Slugger
      def initialize
        # The slugs issued, each with the last number appended to it.
        @used = {} of String => Int32
      end

      def slug(text : String) : String
        base = TextOutline.slug(text)
        res = base
        while @used.has_key?(res)
          res = "#{base}-#{@used[base] += 1}"
        end
        @used[res] = 0
        res
      end
    end
  end

  class TextDocument
    @outline_cache : Array(TextOutline::Entry)?
    @outline_revision : Int64 = -1

    # The document's headings in document order, with unique derived anchors.
    #
    # Memoized heading-aware. `#revision` — bumped by every mutation — is the
    # fast "nothing changed at all" key; on a revision miss the cache is
    # re-validated against the actual heading blocks (`#outline_current?`,
    # allocation-free) before anything is rebuilt. Edits that touch no heading
    # — the overwhelmingly common case while text is typed or streamed between
    # headings — therefore keep returning the same cached array, which is what
    # lets a live consumer (`Widget::TocView`) read this on every
    # `Event::ContentsChanged` without re-slugging the document per keystroke.
    # Only a mutation that changes a heading's level or text, or shifts one to
    # a different block index, falls through to `build_outline`.
    #
    # Blocks inside a `TextToc` frame are excluded: a generated contents list
    # is derived data, and indexing it would make every refresh grow it.
    def outline : Array(TextOutline::Entry)
      if (cached = @outline_cache) && (@outline_revision == revision || outline_current?(cached))
        @outline_revision = revision
        return cached
      end
      @outline_revision = revision
      @outline_cache = build_outline
    end

    # Whether *cached* still describes this document's headings: the same
    # heading blocks at the same indexes, with the same levels and the very
    # same text objects. `TextBlock#text` is memoized and every block mutator
    # drops the memo, so *object identity* proves a heading's text untouched —
    # no content is compared and nothing is allocated. Conservative by design:
    # a rebuilt-but-equal text object just means one spare `build_outline`,
    # never a stale entry.
    private def outline_current?(cached : Array(TextOutline::Entry)) : Bool
      n = 0
      blocks.each_with_index do |b, i|
        bf = b.block_format
        next unless bf.heading?
        next if bf.frame_formats.try(&.any?(TextTocFormat))
        e = cached[n]?
        return false unless e && e.block == i && e.level == bf.heading_level && e.text.same?(b.text)
        n += 1
      end
      n == cached.size
    end

    private def build_outline : Array(TextOutline::Entry)
      slugger = TextOutline::Slugger.new
      res = [] of TextOutline::Entry
      blocks.each_with_index do |b, i|
        bf = b.block_format
        next unless bf.heading?
        next if bf.frame_formats.try(&.any?(TextTocFormat))
        text = b.text
        res << TextOutline::Entry.new(bf.heading_level, text, slugger.slug(text), i)
      end
      res
    end
  end
end
