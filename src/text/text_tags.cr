require "./text_align"

module Crysterm
  # Import/export between `TextDocument` content and the toolkit's native tag
  # markup (`{bold}…{/bold}`, `{red-fg}`, `{#rrggbb-bg}` — the vocabulary
  # widgets render), the "home" interchange format standing in for Qt's HTML.
  # Lossless for the char-format set; newlines separate blocks.
  #
  # Extensions beyond the widget vocabulary are chosen to *degrade cleanly*:
  # all but `{link=…}` match the widget's `TAG_REGEX`, so the widget parser
  # drops them silently instead of leaking text.
  #
  # - `{!block;prop;…}` — block-format prefix, conventionally at the start of
  #   its line. Props: `h1`..`h6` (heading level), `align-left|center|right`,
  #   `indent-N`, `mt-N`/`mb-N` (top/bottom margin), `bg-<color>`, `nobreak`,
  #   `q-N` (quote level), `hr` (horizontal rule), `code`/`code-<lang>` (a
  #   fenced-code line, with its info string; a character a tag name cannot
  #   hold, and `!`, is written `!` and its code in hexadecimal and `!`), and
  #   lists:
  #   `list-<style>` (disc|circle|square|decimal|loweralpha|upperalpha|
  #   lowerroman|upperroman) with optional `li-N` (nesting level) and `ls-N`
  #   (numbering start). *Consecutive* blocks with identical list props join
  #   one `TextList`; a non-list block in between splits it (two adjacent
  #   distinct lists with equal props therefore merge on a round-trip).
  #   Number prefix/suffix are not serialized. Tables: `tbl-N` (column
  #   count) with optional `tal-<spec>` (per-column alignment, one letter
  #   each: `l`eft/`c`enter/`r`ight) on every row block; the same
  #   consecutive-run identity rule as lists makes the rows one
  #   `TextTableFormat` instance, which is what the markdown exporter reads.
  # - Alignment additionally round-trips through the widget-native
  #   `{center}…{/center}` / `{right}…{/right}` wrapping tags — the export
  #   form, since widgets understand it.
  # - `{link=URL}…{/link}` — anchors, with `{`/`}` in the URL percent-encoded.
  #   A plain widget has no anchor rendering and drops the tags, keeping the
  #   link text (both parsers ride `.each_token`, which recognizes the form).
  # - `{dim}`/`{code}`/`{rule}` — flags with no widget/SGR rendering; parsed
  #   and stored (`code` is the semantic verbatim marker, `rule` marks
  #   structural line drawing such as table borders).
  #
  # Unknown tags and stray braces are dropped, matching the widget's
  # drop-malformed policy; `{open}`/`{close}` emit literal braces;
  # `{escape}…{/escape}` passes verbatim; `{/}` resets all char formats. `{|}`,
  # the right-align separator, has no document representation and is dropped.
  module TextTags
    # The canonical tag regex. Owned here — `text/` is the potential future
    # standalone shard, so it must not require widget files — and aliased by
    # `Widget::TAG_REGEX` (the reverse direction, widget requiring text/, is
    # already the require order), so the two spellings cannot drift.
    #
    # The name class is spelled in ASCII: `\w` would take in every Unicode
    # letter and digit (regexes compile with UCP), which `.tag_name_char?`,
    # the tokenizer's reading of the same class, does not.
    TAG_REGEX  = /\{(\/?)([A-Za-z0-9_\-,;!#]*)\}/
    LINK_REGEX = /\{link=([^}]*)\}/

    # Boolean-attribute tag names (aliases match `Tput#_attr`'s).
    FLAG_NAMES = {
      "bold"          => TextCharFormat::Attr::Bold,
      "italic"        => TextCharFormat::Attr::Italic,
      "underline"     => TextCharFormat::Attr::Underline,
      "ul"            => TextCharFormat::Attr::Underline,
      "underlined"    => TextCharFormat::Attr::Underline,
      "strike"        => TextCharFormat::Attr::Strike,
      "strikethrough" => TextCharFormat::Attr::Strike,
      "crossed"       => TextCharFormat::Attr::Strike,
      "crossed_out"   => TextCharFormat::Attr::Strike,
      "inverse"       => TextCharFormat::Attr::Inverse,
      "reverse"       => TextCharFormat::Attr::Inverse,
      "dim"           => TextCharFormat::Attr::Dim,
      "blink"         => TextCharFormat::Attr::Blink,
      "code"          => TextCharFormat::Attr::Code,
      "rule"          => TextCharFormat::Attr::Rule,
    }

    # Canonical open-tag name per attribute, in emission order.
    FLAG_ORDER = [
      {TextCharFormat::Attr::Bold, "bold"},
      {TextCharFormat::Attr::Italic, "italic"},
      {TextCharFormat::Attr::Underline, "underline"},
      {TextCharFormat::Attr::Strike, "strike"},
      {TextCharFormat::Attr::Inverse, "inverse"},
      {TextCharFormat::Attr::Dim, "dim"},
      {TextCharFormat::Attr::Blink, "blink"},
      {TextCharFormat::Attr::Code, "code"},
      {TextCharFormat::Attr::Rule, "rule"},
    ]

    # What `.each_token` yields.
    enum TokenKind
      # A verbatim run: plain text between tags, an `{escape}…{/escape}` body
      # (or the unterminated-escape remainder), or the literal brace of
      # `{open}`/`{close}` — normalized here, consumers never see those tags.
      Text
      # The `{|}` right-align separator.
      Bar
      # A `{link=URL}` opener; the value is the URL, percent-decoded.
      Link
      # A `{name}`/`{/name}` tag per `TAG_REGEX`; the value is the raw name
      # (dash forms as written, compound `{a,b}` unsplit — dispatch is the
      # consumer's), the flag whether it is the `{/...}` closer.
      Tag
    end

    # Whether *c* may appear in a tag name — the character class
    # `[A-Za-z0-9_\-,;!#]` of `TAG_REGEX`. Lets `.each_token` scan a `{tag}`
    # by index instead of an allocating anchored regex match.
    def self.tag_name_char?(c : Char) : Bool
      c.ascii_letter? || c.ascii_number? ||
        c == '_' || c == '-' || c == ',' || c == ';' || c == '!' || c == '#'
    end

    # Lexes tag markup into tokens — the ONE tokenizer both tag consumers
    # ride (`TextTags::Parser` and `Widget#expand_tags`), so the two grammars
    # cannot drift. Yields `{kind, value, closer?}` triples in input order;
    # see `TokenKind` for the vocabulary. A lone `{`/`}` that opens no
    # recognized token is dropped (the shared drop-malformed policy). Returns
    # whether the input ended inside an unterminated `{escape}` — parser
    # state a continuation of the text would inherit.
    #
    # Kept O(n) and allocation-lean deliberately (this is the widget content
    # parser's hot path): a `{escape}`/`{|}` presence test up front skips
    # their per-position checks entirely, tags are scanned by index (no
    # anchored regex `MatchData` per tag), and a plain run between braces is
    # sliced once.
    def self.each_token(text : String, & : TokenKind, String, Bool ->) : Bool
      esc = false
      # Byte offsets throughout: every delimiter is ASCII, which no multi-byte
      # UTF-8 sequence contains, and a char index costs a scan from the start
      # of a text holding non-ASCII.
      pos = 0
      size = text.bytesize
      lbrace = '{'.ord
      rbrace = '}'.ord
      has_escape = text.includes?("{escape}")
      has_bar = text.includes?("{|}")

      while pos < size
        if has_escape
          if !esc && bytes_at?(text, pos, "{escape}")
            pos += 8
            esc = true
            next
          end
          if esc
            # The body may be empty: `{escape}{/escape}` — the natural
            # `"{escape}#{untrusted}{/escape}"` idiom with an empty string —
            # is a terminated pair like any other.
            if close = text.byte_index("{/escape}", pos)
              yield TokenKind::Text, text.byte_slice(pos, close - pos), false if close > pos
              pos = close + 9
              esc = false
              next
            end
            # Unterminated escape: the rest is verbatim.
            yield TokenKind::Text, text.byte_slice(pos, size - pos), false
            break
          end
        end

        if has_bar && bytes_at?(text, pos, "{|}")
          yield TokenKind::Bar, "", false
          pos += 3
          next
        end

        if text.byte_at?(pos) == lbrace
          # `{link=…}` — '=' is outside the tag-name class, so this is
          # checked before the tag scan, mirroring `LINK_REGEX`.
          if bytes_at?(text, pos + 1, "link=") && (close = text.byte_index(rbrace, pos + 6))
            url = text.byte_slice(pos + 6, close - pos - 6)
            yield TokenKind::Link, url.gsub("%7B", "{").gsub("%7D", "}"), false
            pos = close + 1
            next
          end

          slash = text.byte_at?(pos + 1) == '/'.ord
          name_start = slash ? pos + 2 : pos + 1
          k = name_start
          while (nc = text.byte_at?(k)) && tag_name_char?(nc.unsafe_chr)
            k += 1
          end
          if text.byte_at?(k) == rbrace
            param = text.byte_slice(name_start, k - name_start)
            pos = k + 1
            case param
            when "open"  then yield TokenKind::Text, "{", false
            when "close" then yield TokenKind::Text, "}", false
            else              yield TokenKind::Tag, param, slash
            end
            next
          end
        end

        # A run of plain (brace-free) text passes through verbatim, sliced
        # once up to the next brace.
        b1 = text.byte_index(lbrace, pos)
        b2 = text.byte_index(rbrace, pos)
        nb = b1 ? (b2 ? Math.min(b1, b2) : b1) : (b2 || size)
        if nb > pos
          yield TokenKind::Text, text.byte_slice(pos, nb - pos), false
          pos = nb
          next
        end

        # A lone brace that began no recognized token: dropped.
        pos += 1
      end
      esc
    end

    # Whether the bytes of *text* from byte offset *pos* on are *token*'s.
    private def self.bytes_at?(text : String, pos : Int32, token : String) : Bool
      n = token.bytesize
      pos + n <= text.bytesize && text.to_slice[pos, n] == token.to_slice
    end

    # Parses tag markup into detached blocks. A `"\r\n"` or a lone `'\r'`
    # is a line break as a `'\n'` is (`TextDocument.normalize_line_breaks`,
    # as Qt's insertions take them), so no block keeps a `'\r'`.
    def self.parse(text : String) : Array(TextBlock)
      Parser.new.parse(TextDocument.normalize_line_breaks(text))
    end

    # Serializes *blocks* to tag markup; `parse(generate(b))` restores the
    # same appearance.
    # With a *palette*, the document's semantic parts — heading text, `code`
    # (with the code background), `rule`, `dim` (muted) and anchors — are
    # written with that palette's colors as explicit `{#rrggbb-fg}`/`-bg`
    # tags, the way a `TextEdit` would paint them: for a consumer that
    # renders the tags through a plain widget's tag parser (see
    # `Widget::Chat::Transcript`), which has no content slots of its own.
    # Without one, only colors the formats actually store are written.
    def self.generate(blocks : Array(TextBlock), palette : ContentPalette? = nil) : String
      String.build do |io|
        blocks.each_with_index do |b, i|
          io << '\n' if i > 0
          bf = b.block_format
          write_block_prefix(io, bf)
          wrap = TextAlign.align_name(bf.alignment)
          io << '{' << wrap << '}' if wrap
          b.fragments.each { |f| write_fragment(io, f, palette, bf) }
          io << "{/" << wrap << '}' if wrap
        end
      end
    end

    # The `{fg, bg}` *f* is written with: its own colors, else — under a
    # *palette* — the color of the semantic part it belongs to, mirroring
    # `TextEdit`'s paint order (least to most specific: `dim`, `rule`,
    # `code`, the block's heading, an anchor). `nil` = none. A fenced-code line
    # gets the code background too: the block-level `bg-` prop is dropped by a
    # plain widget, so only the fragment-level tag reaches its screen.
    private def self.fragment_colors(f : TextFragment, palette : ContentPalette?, bf : TextBlockFormat) : {Int32?, Int32?}
      fmt = f.format
      fg = fmt.fg
      bg = fmt.bg
      return {fg, bg} unless palette
      fg ||=
        if fmt.anchor?
          palette.link
        elsif bf.heading?
          palette.heading
        elsif fmt.code?
          palette.code
        elsif fmt.rule?
          palette.rule
        elsif fmt.dim?
          palette.muted
        end
      if fmt.code? && (cbg = palette.code_bg)
        bg ||= cbg
      end
      {fg, bg}
    end

    private def self.write_block_prefix(io : IO, bf : TextBlockFormat) : Nil
      props = [] of String
      props << "h#{bf.heading_level}" if bf.heading_level > 0
      props << "indent-#{bf.indent}" if bf.indent > 0
      props << "mt-#{bf.top_margin}" if bf.top_margin > 0
      props << "mb-#{bf.bottom_margin}" if bf.bottom_margin > 0
      if (bg = bf.bg) && bg >= 0
        props << "bg-#{Colors.hex(bg)}"
      end
      props << "nobreak" if bf.non_breakable?
      props << "q-#{bf.quote_level}" if bf.quote_level > 0
      props << "hr" if bf.horizontal_rule?
      # A fenced-code line: `code`, or `code-<lang>` with the fence info
      # string.
      if lang = bf.code_language
        props << (lang.empty? ? "code" : "code-#{encode_lang(lang)}")
      end
      if lf = bf.list_format
        props << "list-#{lf.style.to_s.downcase}"
        props << "li-#{lf.indent}" if lf.indent != 1
        props << "ls-#{lf.start}" if lf.start != 1
        # Per-block task state: a task item of another list (`task`), a
        # plain item of a checkbox one (`no-task`), and [x] vs [ ].
        props << (bf.task? ? "task" : "no-task") if bf.task? != lf.style.checkbox?
        props << "checked" if bf.task? && bf.checked?
      end
      if tf = bf.table_format
        props << "tbl-#{tf.columns}"
        if als = tf.alignments
          props << "tal-#{als.join { |a| table_align_letter(a) }}"
        end
      end
      io << "{!block;" << props.join(';') << '}' unless props.empty?
    end

    # A fence info string as part of a tag name: one with a character out of
    # that class (the `+` of `c++`) would leave the whole tag text, and a `;`
    # ends the prop.
    private def self.encode_lang(lang : String) : String
      lang.gsub { |c| tag_name_char?(c) && c != ';' && c != '!' ? c : "!#{c.ord.to_s(16)}!" }
    end

    # The info string `.encode_lang` wrote as *text*.
    protected def self.decode_lang(text : String) : String
      return text unless text.includes?('!')
      text.gsub(/!([0-9a-f]{1,6})!/) do |s|
        n = $1.to_i(16)
        n <= Char::MAX_CODEPOINT && !(0xd800..0xdfff).includes?(n) ? n.unsafe_chr : s
      end
    end

    # The `tal-` letter of a column alignment; anything but horizontal
    # center/right (including `nil`-ish flags) is the GFM default, left.
    private def self.table_align_letter(a : Tput::AlignFlag) : Char
      return 'c' if a.h_center?
      return 'r' if a.right?
      'l'
    end

    private def self.write_fragment(io : IO, f : TextFragment, palette : ContentPalette? = nil, bf : TextBlockFormat = TextBlockFormat.default) : Nil
      fmt = f.format
      attrs = fmt.attributes
      fg, bg = fragment_colors(f, palette, bf)
      # Openers, outermost first; closers are known literals emitted in
      # reverse below — no per-fragment `closers` array.
      if url = fmt.anchor_href
        io << "{link=" << url.gsub('{', "%7B").gsub('}', "%7D") << '}'
      end
      # An explicit `-1` ("terminal default") is visually the unset base
      # attr — emit nothing, so it degrades to `nil` on re-parse.
      if (c = fg) && c >= 0
        io << '{' << Colors.hex(c) << "-fg}"
      end
      if (c = bg) && c >= 0
        io << '{' << Colors.hex(c) << "-bg}"
      end
      FLAG_ORDER.each do |(attr, name)|
        io << '{' << name << '}' if attrs.includes?(attr)
      end
      text = f.text
      # Single pass: sequential gsubs would re-escape the braces of the
      # `{open}`/`{close}` replacements themselves.
      text = text.gsub(/[{}]/) { |s| s == "{" ? "{open}" : "{close}" } if text.includes?('{') || text.includes?('}')
      io << text
      # Closers, innermost first (reverse of the opener order above).
      FLAG_ORDER.reverse_each do |(attr, name)|
        io << "{/" << name << '}' if attrs.includes?(attr)
      end
      if (c = bg) && c >= 0
        io << "{/" << Colors.hex(c) << "-bg}"
      end
      if (c = fg) && c >= 0
        io << "{/" << Colors.hex(c) << "-fg}"
      end
      io << "{/link}" if fmt.anchor_href
    end

    # The import state machine. Char-format state is per-category: depth
    # counters per boolean attribute, so nesting the same flag twice needs two
    # closes, and stacks for fg/bg/link, where a close restores the enclosing
    # value.
    private class Parser
      @blocks = [] of TextBlock
      @frags = [] of TextFragment
      @block_format : TextBlockFormat = TextBlockFormat.default
      @depth = Hash(TextCharFormat::Attr, Int32).new(0)
      @fg = [] of Int32
      @bg = [] of Int32
      @links = [] of String
      @aligns = [] of Tput::AlignFlag
      # Cached current format; any state change invalidates.
      @fmt : TextCharFormat?
      # Open list run (see `#list_instance`).
      @cur_list : TextListFormat?
      @cur_list_spec : {TextListFormat::Style, Int32, Int32}?
      # Open table run (see `#table_instance`).
      @cur_table : TextTableFormat?
      @cur_table_spec : {Int32, Array(Tput::AlignFlag)?}?

      def parse(text : String) : Array(TextBlock)
        # The lexical layer is the shared `TextTags.each_token` (one grammar
        # with the widget's SGR expander, `Widget#expand_tags`); this state
        # machine owns only the document-format semantics of the tokens.
        TextTags.each_token(text) do |kind, value, slash|
          case kind
          in .text?
            append_text value
          in .bar?
            # `{|}`, the right-align separator, has no document
            # representation and is dropped.
          in .link?
            @links << value
            @fmt = nil
          in .tag?
            handle_tag slash, value
          end
        end
        finish_block
        @blocks
      end

      private def handle_tag(slash : Bool, param : String) : Nil
        if param.blank?
          return unless slash
          # `{/}` resets every char format.
          @depth.clear
          @fg.clear
          @bg.clear
          @links.clear
          @fmt = nil
          return
        end

        # The widget vocabulary combines tags with ','/';' ({bold,underline});
        # split and re-dispatch each part with the same slash. `{!block;…}`
        # owns its ';'-separated props and is excluded.
        if !param.starts_with?("!block") && param.matches?(/[,;]/)
          param.split(/\s*[,;]\s*/).each do |part|
            handle_tag(slash, part) unless part.blank?
          end
          return
        end

        case param
        when "link"
          # Only the closer reaches here — the `{link=…}` opener is its own
          # token kind (`{open}`/`{close}` likewise never reach this: the
          # tokenizer normalizes them into literal-brace text tokens).
          @links.pop? if slash
          @fmt = nil
          return
        when "left", "center", "right"
          if slash
            @aligns.pop?
          else
            af = TextAlign.align_flag(param) || Tput::AlignFlag::Left
            @aligns << af
            @block_format = @block_format.merge(TextBlockFormat.new(alignment: af))
          end
          return
        end

        if param.starts_with?("!block")
          apply_block_props(param) unless slash
          return
        end

        if param.ends_with?("-fg") || param.ends_with?("-bg")
          stack = param.ends_with?("-fg") ? @fg : @bg
          if slash
            stack.pop?
            @fmt = nil
          elsif c = parse_color(param[0...-3])
            stack << c
            @fmt = nil
          end
          return
        end

        if attr = TextTags::FLAG_NAMES[param]?
          if slash
            @depth[attr] -= 1 if @depth[attr] > 0
          else
            @depth[attr] += 1
          end
          @fmt = nil
        end
        # else: unrecognized tag — dropped.
      end

      private def apply_block_props(spec : String) : Nil
        heading = indent = mt = mb = bg = quote = nil
        align = nil
        nobreak = hr = checked = task = nil
        code_language = nil
        list_style = nil
        list_indent = 1
        list_start = 1
        table_columns = nil
        table_aligns = nil
        spec.split(';').each_with_index do |prop, i|
          next if i == 0 # the "!block" marker itself
          # Numeric props go through `prop_int`: an out-of-range value is a
          # malformed prop and drops (the module-wide drop-malformed policy),
          # it must not raise.
          case prop
          when /\Ah([1-6])\z/     then heading = $1.to_i
          when "align-left"       then align = Tput::AlignFlag::Left
          when "align-center"     then align = Tput::AlignFlag::HCenter
          when "align-right"      then align = Tput::AlignFlag::Right
          when /\Aindent-(\d+)\z/ then indent = prop_int($1)
          when /\Amt-(\d+)\z/     then mt = prop_int($1)
          when /\Amb-(\d+)\z/     then mb = prop_int($1)
          when /\Abg-(.+)\z/      then bg = parse_color($1)
          when "nobreak"          then nobreak = true
          when /\Aq-(\d+)\z/      then quote = prop_int($1)
          when "hr"               then hr = true
          when "code"             then code_language = ""
          when /\Acode-(.+)\z/    then code_language = TextTags.decode_lang($1)
          when /\Alist-(\w+)\z/   then list_style = TextListFormat::Style.parse?($1)
          when /\Ali-(\d+)\z/     then list_indent = prop_int($1, 1) || list_indent
          when /\Als-(\d+)\z/     then list_start = TextListFormat.sanitize_start($1.to_i? || list_start)
          when "checked"          then checked = true
          when "task"             then task = true
          when "no-task"          then task = false
          when /\Atbl-(\d+)\z/    then table_columns = prop_int($1, 1)
          when /\Atal-([lcr]+)\z/ then table_aligns = $1.chars.map { |c| table_align_flag(c) }
          end
        end
        lf = list_style ? list_instance(list_style, list_indent, list_start) : nil
        # `tal-` without `tbl-` is dropped; a column count of 0 is malformed.
        tf = table_columns ? table_instance(table_columns, table_aligns) : nil
        @block_format = @block_format.merge(TextBlockFormat.new(
          alignment: align, indent: indent, top_margin: mt, bottom_margin: mb,
          bg: bg, heading_level: heading, non_breakable: nobreak,
          quote_level: quote, horizontal_rule: hr, checked: checked, task: task,
          list_format: lf, table_format: tf, code_language: code_language))
      end

      # The most a numeric block prop counts (cells, rows, levels, columns):
      # the HTML importer's bound for its margins, far past anything a view
      # lays out and far short of what the `Int32` layout arithmetic and
      # the per-level, per-column loops downstream can take.
      MAX_PROP = 1000

      # A numeric prop's value, or nil — the prop dropped — when it is not
      # within *min* and `MAX_PROP`.
      private def prop_int(digits : String, min : Int32 = 0) : Int32?
        n = digits.to_i? || return
        n >= min && n <= MAX_PROP ? n : nil
      end

      # Consecutive blocks with identical list props share one
      # `TextListFormat` instance — that IS list identity; a finished block
      # without list props resets the run (see `#finish_block`).
      private def list_instance(style : TextListFormat::Style, indent : Int32, start : Int32) : TextListFormat
        spec = {style, indent, start}
        if (cur = @cur_list) && @cur_list_spec == spec
          cur
        else
          @cur_list_spec = spec
          @cur_list = TextListFormat.new(style: style, indent: indent, start: start)
        end
      end

      # Consecutive blocks with an identical `tbl-`/`tal-` spec share one
      # `TextTableFormat` instance — the row-grouping identity the markdown
      # exporter relies on (`TextTable`'s `same?` convention); a finished
      # block without table props resets the run (see `#finish_block`).
      private def table_instance(columns : Int32, alignments : Array(Tput::AlignFlag)?) : TextTableFormat
        spec = {columns, alignments}
        if (cur = @cur_table) && @cur_table_spec == spec
          cur
        else
          @cur_table_spec = spec
          @cur_table = TextTableFormat.new(columns: columns, alignments: alignments)
        end
      end

      private def table_align_flag(c : Char) : Tput::AlignFlag
        case c
        when 'c' then Tput::AlignFlag::HCenter
        when 'r' then Tput::AlignFlag::Right
        else          Tput::AlignFlag::Left
        end
      end

      # `nil` = unknown color (tag dropped); `-1` only for the explicit
      # `default`. Multi-word tag names use dashes (`light-blue`), TermColors
      # names are squashed (`lightblue`).
      private def parse_color(spec : String) : Int32?
        return -1 if spec == "default"
        c = Colors.convert_cached(spec.starts_with?('#') ? spec : spec.delete('-'))
        c == -1 ? nil : c
      end

      private def current_format : TextCharFormat
        @fmt ||= begin
          attrs = TextCharFormat::Attr::None
          @depth.each { |a, d| attrs |= a if d > 0 }
          TextCharFormat.new(attrs, attrs, @fg.last?, @bg.last?, @links.last?, nil)
        end
      end

      private def append_text(str : String) : Nil
        return if str.empty?
        if str.includes?('\n')
          parts = str.split('\n')
          parts.each_with_index do |part, i|
            finish_block if i > 0
            @frags << TextFragment.new(part, current_format) unless part.empty?
          end
        else
          @frags << TextFragment.new(str, current_format)
        end
      end

      private def finish_block : Nil
        @blocks << TextBlock.new(@frags, @block_format)
        # A block without list props ends the current list run — the next
        # list block starts a fresh `TextList`.
        @cur_list = @cur_list_spec = nil if @block_format.list_format.nil?
        # Likewise a block without table props ends the current table run.
        @cur_table = @cur_table_spec = nil if @block_format.table_format.nil?
        @frags = [] of TextFragment
        # A still-open alignment tag carries into the next block.
        @block_format = (af = @aligns.last?) ? TextBlockFormat.new(alignment: af) : TextBlockFormat.default
      end
    end
  end

  class TextDocument
    # Builds a document from tag markup (see `TextTags`).
    def self.from_tags(text : String) : TextDocument
      doc = TextDocument.new
      doc.set_tags(text)
      doc
    end

    # Replaces the whole content from tag markup. Same reset semantics as
    # `set_plain_text` (not undoable, cursors rewind). Returns the assigned
    # text.
    def set_tags(text : String) : String
      replace_content(TextTags.parse(text))
      text
    end

    # `=`-setter spelling of `#set_tags`.
    def tags=(text : String) : String
      set_tags(text)
    end

    # The content as tag markup (see `TextTags`). With a *palette*, the
    # semantic parts are written in its colors (`TextTags.generate`).
    def to_tags(palette : ContentPalette? = nil) : String
      TextTags.generate(blocks_mut, palette)
    end
  end

  class TextDocumentFragment
    # Builds a detached fragment from tag markup (see `TextTags`).
    def self.from_tags(text : String) : TextDocumentFragment
      new(TextTags.parse(text))
    end

    # The fragment as tag markup (see `TextTags`). With a *palette*, the
    # semantic parts are written in its colors (`TextTags.generate`).
    def to_tags(palette : ContentPalette? = nil) : String
      TextTags.generate(@blocks, palette)
    end

    # Alias for `#to_tags` — the bare-reader spelling the document also has.
    def tags : String
      to_tags
    end
  end
end
