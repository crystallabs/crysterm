require "html5"

module Crysterm
  module CSS
    # Resolves a `Stylesheet` against a live widget tree and writes the computed
    # `Style`/`Styles` back onto each widget.
    #
    # The flow, per `#apply`:
    #
    # 1. Render the tree to the CSS document (`Window#to_html`) and parse it.
    # 2. Index every node's `data-uid` back to its `Widget` (and sub-style slot).
    # 3. Match every rule with the `html5` selector engine exactly once (the
    #    document is state-independent), accumulating the matched declarations
    #    keyed by widget/slot/state and tagged with tier, specificity and order.
    #    `@media` rules whose condition doesn't match the terminal are skipped.
    #    A base rule is folded into `normal` plus only those states that have a
    #    state-specific rule; the rest lazily fall back to `normal`.
    # 4. Fold each accumulation (sorted by `{tier, specificity, order}`) onto a
    #    copy of the widget's existing style — default < author < widget sheet
    #    < inline `@style` < author/widget state rules < `!important` (the
    #    `TIER_*` constants) — so CSS overrides only what it specifies and
    #    leaves widget defaults intact. Geometry declarations write the widget
    #    itself (not the `Style`).
    # 5. Inherit the (inheritable) `color` down the tree where unset.
    #
    # Application is non-destructive and opt-in: only widget/state pairs a rule
    # actually matched are touched, and each is marked `css_styled` so `#style`
    # returns the computed (inline-folded) result.
    module Cascade
      # Cascade origin/priority tiers, lowest to highest. A declaration in a
      # higher tier always wins over a lower one regardless of specificity.
      TIER_DEFAULT = 0 # default/UA stylesheet (base *and* state rules)
      TIER_AUTHOR  = 1 # normal author rules (base), window/app level
      # A widget's own stylesheet (`Widget#stylesheet=`), scoped to its
      # subtree. Above the window-level author rules (Qt: the nearer sheet
      # wins) but below the inline `@style`.
      TIER_WIDGET = 2
      TIER_INLINE = 3 # inline `@style`
      # An author-origin *state* rule (`:hover`/`:selected`/…) or `selection-*`
      # sorts here, above the inline base style — a themed highlight must show
      # even on a widget given an inline base `background`/`color`. (A
      # default/UA-origin state rule stays at `TIER_DEFAULT`, so an author
      # *base* rule still overrides it.)
      TIER_AUTHOR_STATE = 4
      # A widget-sheet state rule: above author state rules, mirroring the
      # base-tier ordering.
      TIER_WIDGET_STATE = 5
      TIER_IMPORTANT    = 6 # `!important` declarations

      # Order-component bias between same-tier sheets: entries from the
      # second, third, … sheet at one tier are shifted by this per slot, so an
      # equal-`{tier, layer, specificity}` tie resolves to the later sheet
      # (the sort is not stable, and per-sheet `rule.order` ranges collide).
      # Far above any real sheet's rule count and `SELECTION_ORDER_BIAS`.
      # `Int64` so a tier with hundreds of per-widget sheets (each widget's own
      # `stylesheet=`/`add_stylesheet` contributes one slot) can't overflow the
      # order component this multiplies into.
      SHEET_ORDER_BIAS = 10_000_000_i64

      # An accumulated match: `{tier, layer_rank, specificity, order,
      # declarations}`, sorted by the first four (origin/importance, then
      # `@layer`, then specificity, then source order) so the winning
      # declaration applies last. `order` is `Int64` so `SHEET_ORDER_BIAS`
      # biasing across many same-tier sheets can't overflow it.
      alias Entry = Tuple(Int32, Int32, Tuple(Int32, Int32, Int32), Int64, Hash(String, String))

      # Resolves the author *stylesheet* (plus the default stylesheet beneath it)
      # against the tree rooted at *window*, matching against the prebuilt CSS
      # document *doc*.
      #
      # *cached_variables*/*cached_resolved* are the window's cross-cascade
      # `var()` caches; both are rebuilt here when omitted (see `apply_sheets`).
      def self.apply(stylesheet : Stylesheet, window : Window, doc : HTML5::Node, scope : Set(Widget)? = nil,
                     cached_variables : Hash(String, String)? = nil, cached_resolved : Hash(String, String)? = nil) : Nil
        apply_sheets([{CSS.default_stylesheet, TIER_DEFAULT, nil.as(Widget?)}, {stylesheet, TIER_AUTHOR, nil.as(Widget?)}],
          window, doc, scope, cached_variables, cached_resolved)
      end

      # Resolves a list of `{stylesheet, base_tier, subtree owner}` sources,
      # lowest tier first, against *window*, matching against the pre-parsed
      # *doc* (the window owns parsing and caches it). Higher tiers win
      # regardless of specificity. A non-`nil` owner scopes that sheet's
      # matches to the owner widget and its descendants (a `Widget#stylesheet`);
      # `nil` matches the whole tree. When *scope* is given, only widgets in
      # that set have their styles recomputed (incremental update); selector
      # matching is still over the whole document so ancestor/sibling context
      # is correct.
      #
      # *cached_variables* (the custom properties merged across *sheets*) and
      # *cached_resolved* (the per-value `var()` resolution memo) are a pure
      # function of *sheets*, so the window hands in copies it keeps across
      # cascades. Both are rebuilt here when omitted, keeping this
      # callable standalone.
      #
      # *rematch*, when given, says *doc* is the same parsed document the
      # previous cascade matched against, patched in place so that only the
      # listed selector tokens (`.class`, `#id`, `[attr`) changed on any node:
      # a rule mentioning none of them is served from the window's rule-match
      # cache instead of being run again. `nil` re-matches every rule and
      # refills the cache.
      #
      # Deliberately one flat resolver walk (the benchmarked cascade hot path);
      # splitting it to satisfy the metric would spread cascade state across
      # helpers.
      # ameba:disable Metrics/CyclomaticComplexity
      def self.apply_sheets(sheets : Array(Tuple(Stylesheet, Int32, Widget?)), window : Window, doc : HTML5::Node, scope : Set(Widget)? = nil,
                            cached_variables : Hash(String, String)? = nil, cached_resolved : Hash(String, String)? = nil,
                            rematch : Set(String)? = nil) : Nil
        return if sheets.all?(&.[0].rules.empty?)

        # Reuse the window's structurally-cached widget index instead of
        # re-walking the whole tree (and re-interning `uid::slot` strings) every
        # cascade; `index_tree` rebuilds it only on a structural change.
        index = window.css_widget_index { index_tree(window) }

        # Per-rule matches against *doc*, kept across cascades (see *rematch*).
        matches = window.css_rule_matches(doc)
        matches.clear if rematch.nil?

        # Match each distinct structural selector at most once per cascade (the
        # same selector can recur across tiers, states and `@media` blocks).
        selector_cache = Hash(String, Array(HTML5::Node)).new

        # Backward/only structural pseudo-classes (`:last-child`, ...) must count
        # only real child widgets, but the document trails each widget's real
        # children with sub-element/extra pseudo-nodes. When such nodes exist,
        # match those rules against a *structural* document (built lazily, once)
        # that omits the pseudo-nodes; slot nodes still match against the full
        # document.
        # Cached alongside the index above (it can only change with it), so this
        # isn't a fresh scan of every key on every cascade.
        has_slots = window.css_widget_index_has_slots?
        structural_doc : HTML5::Node? = nil
        structural_cache = Hash(String, Array(HTML5::Node)).new
        # `data-uid -> structural node`, for the slot-subject split's host
        # lookups. Built lazily, only on cascades where such a rule fires.
        structural_hosts : Hash(String, HTML5::Node)? = nil

        # Terminal metrics for `@media` evaluation.
        media_width = window.width
        media_height = window.height
        media_colors = begin
          window.color_count.to_i32
        rescue
          0x1000000
        end
        media_glyphs = window.glyph_tier.value.to_i32

        # Variables merge across sheets in order, so a later (higher-priority)
        # sheet's custom properties win. A `Stylesheet`'s `variables` hash is
        # only ever populated at parse time, so the merge is fixed for as long as
        # the sheets are — the window hands in the merge (and the resolution memo
        # below) it built once, and only a standalone call rebuilds them here.
        variables = cached_variables || begin
          merged = {} of String => String
          sheets.each { |entry| merged.merge!(entry[0].variables) }
          merged
        end
        # `variables` is fixed for the whole cascade, so each distinct property
        # *value* resolves to the same string every time; memoizing keeps the
        # theme's handful of `var(--surface)`-style values from being re-resolved
        # thousands of times. Keyed by the raw value string against a fixed
        # `variables`, so the memo stays valid across cascades too.
        resolved = cached_resolved || {} of String => String

        # Match each rule against the document exactly once: state is carried on
        # the rules, not the nodes, so no need to re-run a selector per state.
        # Base rules (no state pseudo) are collected separately from
        # state-specific rules so they fold into only the states actually needed.
        base = Hash(String, Array(Entry)).new                    # key -> base entries
        acc = Hash(Tuple(String, WidgetState), Array(Entry)).new # {key, state} -> state entries
        stated_keys = Hash(String, Set(WidgetState)).new         # key -> states with own rules
        # `selection-color`/`selection-background-color` declarations, rewritten to
        # `color`/`background-color` and destined for the `:selected` state (Qt's
        # selection colors are a state-independent appearance, like geometry).
        sel_acc = Hash(String, Array(Entry)).new # key -> selected-state entries
        # State rules' entries that declare an edge (`top`/`left`/…), which nudge
        # the state's box. Kept apart from `acc`, where the base rules are folded
        # into each state too: a base rule's edge is the widget's position, not a
        # nudge of the state.
        edge_acc = Hash(Tuple(String, WidgetState), Array(Entry)).new

        # Per-tier sheet slot, driving `SHEET_ORDER_BIAS` (the first sheet at a
        # tier is unbiased, so the common default+author case copies nothing).
        tier_slots = Hash(Int32, Int32).new(0)
        sheets.each do |(sheet, tier, owner)|
          bias = tier_slots[tier].to_i64 * SHEET_ORDER_BIAS
          tier_slots[tier] += 1
          sheet.rules.each_with_index do |rule, rule_index|
            next if rule.selector.empty?
            if mq = rule.media
              next unless mq.matches?(media_width, media_height, media_colors, media_glyphs)
            end
            match_key = {sheet, rule_index}
            if rematch && !rule_mentions?(rule, rematch) && (cached = matches[match_key]?)
              nodes = cached
            elsif has_slots && backward_structural?(rule.selector)
              # Real child widgets *and* extra pseudo-nodes (table `Row`/`Cell`,
              # which carry a `:` in their slot key) are matched against the
              # sub-element-free structural document, so their backward/only
              # structural pseudos count only real siblings and rows — not the
              # trailing scrollbar/track/label nodes. Only the *sub-element*
              # pseudo-nodes (`::scrollbar`/`::track`/`::label`, no `:` in the
              # slot) still come from the full document, where alone they exist.
              # Cached on the `Window` across cascades; the `||=` memoizes within
              # this cascade so the string isn't re-serialized per rule.
              sdoc = structural_doc ||= window.css_structural_document
              real = matched_nodes(sheet, sdoc, rule, structural_cache)
              # A slot-subject rule (`Box:last-child::scrollbar`, lowered to
              # `.Box:last-child .Scrollbar`) can't run wholesale against
              # either document: the slot node exists only in the full one,
              # where the prefix's backward pseudo miscounts (and the engine
              # can't even compile some shapes, e.g. a child combinator
              # followed by a descendant one). Split it — prefix against the
              # structural document, slot compound against the full one,
              # joined by host uid. Non-slot subjects fall back to the plain
              # full-document match.
              slots =
                if split = split_slot_selector(rule.selector)
                  hosts = structural_hosts ||= uid_node_index(sdoc)
                  slot_subject_nodes(sheet, doc, sdoc, rule, split, selector_cache, structural_cache, hosts)
                else
                  matched_nodes(sheet, doc, rule, selector_cache).select { |node| sub_element_uid?(node) }
                end
              nodes = real + slots
              matches[match_key] = nodes
            else
              nodes = matched_nodes(sheet, doc, rule, selector_cache)
              matches[match_key] = nodes
            end
            # A state pseudo-class rule (`:hover`/`:selected`/`:focus`/…) is more
            # specific than the state-agnostic inline `@style`: a themed
            # selection/hover highlight must show even over an inline base
            # `background`/`color`. So an *author* state rule's normal
            # declarations sort at `TIER_AUTHOR_STATE`, while default/UA state
            # rules (and any base rule) stay at their sheet tier. `!important`
            # still outranks all.
            next if nodes.empty?
            entries = bias_entries(rule_entries(sheet, rule_index, rule, rule.state ? state_tier(tier) : tier), bias)
            sel_entries = bias_entries(selection_entries(sheet, rule_index, rule, tier), bias)
            next if entries.empty? && sel_entries.empty?
            nudges = sheet.has_geometry? && (rule_state = rule.state) && !rule_state.normal? &&
                     entries.any?(&.[4].any? { |property, _| Geometry.offset_property?(property) })
            nodes.each do |node|
              key = node["data-uid"]?.try(&.val)
              next unless key
              # Only the widgets being recomputed consume what accumulates
              # below (every later pass filters on *scope*), so an out-of-scope
              # match is dropped here rather than accumulated and ignored.
              next if scope && !in_scope?(index, key, scope)
              # A widget-scoped sheet styles only its owner's subtree,
              # whatever its selectors matched elsewhere in the document.
              next if owner && !in_subtree?(index, key, owner)
              unless entries.empty?
                if state = rule.state
                  (acc[{key, state}] ||= [] of Entry).concat entries
                  (edge_acc[{key, state}] ||= [] of Entry).concat entries if nudges
                  (stated_keys[key] ||= Set(WidgetState).new) << state
                  # A state rule on a sub-element (`uid::slot:hover`) marks only
                  # the slot key stated, yet `touched` derives the parent uid and
                  # materializes the parent's Hovered style. Unless the parent is
                  # also marked stated, the base fold never reaches that state and
                  # the widget flashes unstyled while hovered/focused.
                  mark_parent_stated stated_keys, key, state
                else
                  (base[key] ||= [] of Entry).concat entries
                end
              end
              # `selection-*` always feeds the selected state regardless of the
              # rule's own state pseudo. Mark it stated so the base rule folds
              # into it too (selected = base + selection overrides).
              unless sel_entries.empty?
                (sel_acc[key] ||= [] of Entry).concat sel_entries
                (stated_keys[key] ||= Set(WidgetState).new) << WidgetState::Selected
                mark_parent_stated stated_keys, key, WidgetState::Selected
              end
            end
          end
        end

        # Fold base entries into `normal` plus any state that has its own rules
        # for that key (so e.g. a focused style is `base + :focus`). States with
        # no rules fall back to `normal` lazily at render time.
        base.each do |key, entries|
          own = stated_keys[key]?
          sep = key.index("::")
          # A sub-element slot, as opposed to a widget key or a
          # state-independent extra (`:`-bearing) slot such as a table cell.
          sub_element = sep ? key.index(':', sep + 2).nil? : false
          # Fast path for the common key with base rules, no state rules and no
          # parent-state fold either (a widget key, or an extra slot — one per
          # cell of a styled table): fold straight into Normal without
          # allocating a throwaway one-element Set.
          if own.nil? && !sub_element
            (acc[{key, WidgetState::Normal}] ||= [] of Entry).concat entries
            next
          end
          states = own.try(&.dup) || Set(WidgetState).new
          states << WidgetState::Normal
          # A sub-element key (`uid::slot`) lives inside the parent widget's
          # per-state styles, so it must also fold into every state the parent is
          # materialized in — otherwise a widget given an explicit state (a
          # focused `Input` via `Input:focus`) materializes that state with a
          # pristine sub-element, dropping a base `ProgressBar::indicator` rule
          # on the focused bar alone. Extra (`:`-bearing) slots are
          # state-independent, so skip them.
          if sep && sub_element
            stated_keys[key[0, sep]]?.try { |ps| states.concat ps }
          end
          states.each { |state| (acc[{key, state}] ||= [] of Entry).concat entries }
        end

        # Fold the rewritten `selection-*` entries onto the selected state, after
        # the base fold so they sort after (and override) the base
        # `color`/`background-color` on an equal-specificity tie.
        sel_acc.each do |key, entries|
          (acc[{key, WidgetState::Selected}] ||= [] of Entry).concat entries
        end

        touched = Set(Tuple(String, WidgetState)).new
        acc.each_key { |(key, state)| touched << {uid_of(key), state} }

        # Reset every recomputed widget to its pristine pre-CSS styles before
        # (re)applying rules. This is what makes the cascade non-stale: a widget
        # that stopped matching a rule, or whose inherited value changed, starts
        # clean rather than building on its previous computed styles.
        # (Inherited-into widgets aren't `css_styled`, so every candidate is
        # reset, not just matched ones.)
        #
        # The roots of a scoped recompute (a scoped widget whose parent isn't
        # scoped) are collected in the same walk, for the scoped inheritance
        # pass at the end. Unused — and left empty — on a full cascade.
        scoped_roots = [] of Widget
        each_recompute_candidate(index, scope) do |widget|
          widget.css_reset_to_base

          # Fold the full inline `@style` onto `normal`, the fallback state every
          # unset state defers to. The per-state inline fold below only runs for
          # states a rule actually touches, so a widget themed only for, say,
          # `:selected` would otherwise have its inline `border`/`bg` folded into
          # that state alone while `normal` reverted to pristine. Touched states
          # are reset to pristine again below and re-fold inline at the correct
          # tier, so this never double-applies.
          if inl = widget.inline_style
            fold_inline widget.styles.normal, inl
          end

          if s = scope
            parent = widget.parent
            scoped_roots << widget unless parent && s.includes?(parent)
          end
        end

        # Give every touched (widget, state) its own `Style` (fresh pristine
        # dup) and apply its declarations, in one walk. A state that otherwise
        # falls back to `normal` would, if mutated in place by a sub-element
        # rule, leak into `normal` — so materialization must still happen for
        # every touched pair before the *sub-element* pass below, which this
        # single walk (running wholly before it) satisfies.
        #
        # Geometry declarations are rare, but finding them costs a re-walk
        # of every winning declaration of every touched widget. Hoist the
        # per-sheet flag so a sheet without any skips that walk outright. (The
        # inline `@style` is a `Style`, which can't carry geometry, so the
        # stylesheets are the only source.)
        any_geometry = sheets.any?(&.[0].has_geometry?)
        # Materializing and applying share this one walk over `touched`: sound
        # because the apply body reads only the pair's own just-stored `Style`,
        # the widget's own inline `@style` and the widget's geometry — never
        # another pair's state style — so no pair depends on a later one having
        # been materialized first.
        #
        # Apply order within a pair: author/default/widget-sheet declarations,
        # then inline `@style`, then state tiers and `!important`. Every touched widget is
        # processed (even one matched only via a sub-element) so its inline style
        # still folds in, and is marked `css_styled` so `#style` returns the
        # computed result. Out-of-scope widgets keep their already-computed
        # styles (incremental update).
        touched.each do |(uid, state)|
          next unless target = index[uid]?
          widget = target[0]
          next unless scope.nil? || scope.includes?(widget)
          style = base_state_style(widget, state)
          set_state_style widget, state, style
          entries = acc[{uid, state}]? || EMPTY_ENTRIES
          apply_entries_with_inline style, entries, variables, resolved, widget.inline_style
          # Geometry/layout is per-widget, not per-state: apply once from the
          # (now sorted) normal-state entries. In a *state* rule the edge
          # properties instead mean a relative positional nudge (Qt's QSS
          # `:pressed { top: 1; left: 1 }`), stored on the state's style.
          if state.normal?
            apply_geometry widget, entries, variables, resolved if any_geometry
          elsif edges = edge_acc[{uid, state}]?
            sort_entries! edges
            apply_state_offsets style, edges, variables, resolved
          end
          widget.css_styled = true
        end

        # Sub-element styles build on the now-current per-state style. Extra
        # slots (those with a `:` — e.g. a table cell `cell:0:1`) are routed to
        # the widget's own per-slot storage instead of a `Style` sub-style.
        #
        # A whole-row extra slot (`::row:N`, `Row { ... }`) fans its computed
        # style out onto the row's cells, establishing the per-cell base a
        # `Cell`/`Cell:nth-child(...)` rule then layers on top. So row slots must
        # be applied *before* cell slots; `acc` is an unordered hash, hence the
        # sort (order among cells, or among rows, is immaterial).
        # Collect only the sub-element (`::`) keys directly instead of `to_a`-ing
        # the whole accumulation hash (one entry per touched widget/state) and
        # discarding the majority. The `::row:`-presence test the sort needs is
        # folded into the same single pass.
        subs = [] of Tuple(Tuple(String, WidgetState), Array(Entry))
        has_row = false
        acc.each do |key_tuple, entries|
          next unless key_tuple[0].includes?("::")
          subs << {key_tuple, entries}
          has_row = true if key_tuple[0].includes?("::row:")
        end
        subs.sort_by! { |((key, _state), _entries)| key.includes?("::row:") ? 0 : 1 } if has_row
        subs.each do |(key, state), entries|
          next unless target = index[key]?
          widget, slot = target
          next unless slot
          next unless scope.nil? || scope.includes?(widget)
          if slot.includes?(':')
            # Extra slots (a table cell `cell:0:1`) have state-*independent*
            # storage — one `Style` per cell — but `acc` is keyed per-{key,
            # state}, so processing every state would race last-write-wins. Only
            # the Normal (base) entries apply; state-specific ones are dropped,
            # since the slot can't represent them.
            next unless state.normal?
            base = widget.css_extra_base_style(slot).dup
            apply_entries base, entries, variables, resolved
            widget.css_set_extra_style(slot, base)
          else
            state_style = get_state_style(widget, state)
            sub = state_style.sub_style(slot).dup
            # Inline sub-styles outrank default/author sub-element rules, the
            # same inline-beats-stylesheet contract the main style honors.
            # Interleaved at `TIER_INLINE` so `!important` sub-element rules
            # still win over it.
            inline_sub = widget.inline_style.try &.raw_sub_style(slot)
            apply_entries_with_inline sub, entries, variables, resolved, inline_sub
            state_style.set_sub_style slot, sub
          end
        end

        # A scoped cascade resets and recomputes only the widgets in
        # *scope*, so inheritance only has to re-run over those subtrees — not
        # the whole tree. Correctness rests on two properties of the scope:
        #
        # * it is subtree-closed (`Window#css_scope_widgets` expands every dirty
        #   root with `self_and_each_descendant`), so no out-of-scope widget has an
        #   in-scope parent — i.e. `scoped_roots` covers every scoped widget,
        #   and each root's parent style is final for this cascade; and
        # * an out-of-scope widget's own style and its parent's are both
        #   untouched this cascade, so its inherited values are exactly what a
        #   previous cascade already wrote — and `inherit_props` only writes
        #   where the target leaves the property unspecified, making the visit a
        #   no-op.
        #
        # `scoped_roots` is drawn from the index-filtered reset walk, so a stale
        # dirty root that has since moved to another window can't drag a foreign
        # subtree into this window's inheritance pass.
        if scope
          scoped_roots.each { |root| inherit_into root, root.parent.try(&.styles.normal) }
        else
          inherit window
        end
      end

      EMPTY_ENTRIES = [] of Entry

      # `WidgetState.values` minus `Normal`, hoisted once so the per-widget
      # inheritance tree-walk (`inherit_into`) doesn't heap-allocate a fresh
      # Array(WidgetState) on every non-root widget every cascade.
      private NON_NORMAL_STATES = WidgetState.values.reject(&.normal?)

      # Whether *node* has a descendant (or, with `:scope`, relative element)
      # matching the `:has(...)` inner selector (in `Selectors.engine_form`,
      # so a presence-only `[attr]` inside it keeps the combinator after it).
      #
      # Only a `:scope`-relative inner has to be compiled against *node*; any
      # other compiles once on *sheet* and is reused for every candidate node.
      private def self.has_descendant?(sheet : Stylesheet, node : HTML5::Node, inner : String) : Bool
        if inner.matches?(SCOPE_PSEUDO)
          !node.css(Selectors.engine_form(inner)).empty?
        elsif compiled = sheet.compiled_selector(inner)
          !compiled.select(node).empty?
        else
          false
        end
      rescue
        false
      end

      # A `:scope` pseudo-class in a `:has(...)` inner selector.
      SCOPE_PSEUDO = /:scope/i

      # Runs *selector* (compiled by and cached on *sheet*, reused across
      # cascades) against this cascade's *doc*. An unparseable selector compiles
      # to `nil` and matches nothing; a raising select also yields nothing.
      private def self.select_nodes(sheet : Stylesheet, doc : HTML5::Node, selector : String) : Array(HTML5::Node)
        if compiled = sheet.compiled_selector(selector)
          begin
            compiled.select(doc)
          rescue
            [] of HTML5::Node
          end
        else
          [] of HTML5::Node
        end
      end

      # Selectors bearing a backward/only structural pseudo-class, whose sibling
      # counting must exclude the trailing sub-element/extra pseudo-nodes.
      # `:nth-last-` covers both `:nth-last-child` and `:nth-last-of-type`.
      BACKWARD_STRUCTURAL = /:(?:last-child|only-child|last-of-type|only-of-type|nth-last-)/

      private def self.backward_structural?(selector : String) : Bool
        selector.matches?(BACKWARD_STRUCTURAL)
      end

      # Nodes matching *rule* against *doc*: the compiled selector's matches,
      # then the relational `:has`/ancestor-`:has` post-filters (the engine has
      # no native `:has`). *cache* memoizes selector results for *doc*; pass a
      # per-document cache so full- and structural-document results don't collide.
      private def self.matched_nodes(sheet : Stylesheet, doc : HTML5::Node, rule : Rule, cache : Hash(String, Array(HTML5::Node))) : Array(HTML5::Node)
        nodes = cache.fetch(rule.selector) do
          cache[rule.selector] = select_nodes(sheet, doc, rule.selector)
        end
        apply_relational_filters sheet, doc, rule, nodes, cache
      end

      # The relational `:has`/ancestor-`:has` post-filters shared by
      # `matched_nodes` and `slot_subject_nodes` (the engine has no native
      # `:has`).
      #
      # Both filters are **non-destructive** (`select`, never `select!`):
      # `matched_nodes` hands in the array stored in *cache*, and mutating it in
      # place would corrupt the per-cascade selector cache for every later rule
      # sharing that selector.
      private def self.apply_relational_filters(sheet : Stylesheet, doc : HTML5::Node, rule : Rule, nodes : Array(HTML5::Node), cache : Hash(String, Array(HTML5::Node))) : Array(HTML5::Node)
        # `:has(...)` — keep only nodes with a descendant matching the inner
        # selector.
        if has = rule.has
          nodes = nodes.select { |node| has_descendant?(sheet, node, has) }
        end
        # Ancestor-position `:has(...)` (`Form:has(.error) Button`): the
        # structural selector already pins the subject under the qualifier
        # compound; additionally require a matching ancestor satisfying the
        # relational `:has` (has an `inner` descendant). All conditions AND.
        if anc = rule.ancestor_has
          anc.each do |(qualifier, inner)|
            qualified = qualified_ancestors(sheet, doc, qualifier, inner, cache)
            nodes = qualified.empty? ? [] of HTML5::Node : nodes.select { |node| descends_from?(node, qualified) }
          end
        end
        nodes
      end

      # Whether *node* is a sub-element pseudo-node — a `uid::slot` `data-uid`
      # whose slot part carries no further `:` (extra slots like a table's
      # `row:0`/`cell:0:1` match structurally, not here).
      private def self.sub_element_uid?(node : HTML5::Node) : Bool
        return false unless k = node["data-uid"]?
        sep = k.val.index("::")
        sep ? k.val.index(':', sep + 2).nil? : false
      end

      # The subject compound `lower_sub_elements` emits for a `::slot`: a single
      # capitalized class, optionally with attribute selectors.
      SLOT_COMPOUND = /\A\.[A-Z][a-zA-Z0-9_-]*(?:\[[^\]]*\])*\z/

      # Splits a rule selector whose subject is a slot compound into `{prefix,
      # combinator, compound}` at the last top-level combinator (quote- and
      # bracket-aware). Returns nil — caller falls back to the plain
      # full-document match — when the subject isn't a slot compound, the final
      # combinator is a sibling one, or there is no prefix at all.
      #
      # Kin of `Selectors.split_subject`, built on the same shared skip
      # primitives (`Selectors.skip_string`/`skip_balanced`) — but not
      # replaceable by it: this scan must also report *which* combinator ends
      # the prefix (`' '` vs `'>'`, to pick descendant vs child host matching)
      # and the prefix *without* its trailing combinator run, which
      # `split_subject`'s `{prefix-incl-combinator, subject}` shape drops.
      private def self.split_slot_selector(selector : String) : Tuple(String, Char, String)?
        n = selector.size
        i = 0
        comb = ' '
        prefix_end = -1
        subject_start = -1
        while i < n
          case selector[i]
          when '"', '\''
            i = Selectors.skip_string(selector, i)
          when '['
            i = Selectors.skip_balanced(selector, i, '[', ']')
          when '('
            i = Selectors.skip_balanced(selector, i, '(', ')')
          when ' ', '>', '+', '~'
            prefix_end = i
            comb = ' '
            while i < n && ((c = selector[i]) == ' ' || c == '>' || c == '+' || c == '~')
              comb = c unless c == ' '
              i += 1
            end
            subject_start = i
          else
            i += 1
          end
        end
        return if subject_start <= 0 || subject_start >= n
        return unless comb == ' ' || comb == '>'
        compound = selector[subject_start..]
        return unless compound.matches?(SLOT_COMPOUND)
        prefix = selector[0, prefix_end].strip
        return if prefix.empty?
        {prefix, comb, compound}
      end

      # Matches a backward-structural slot-subject rule via its *split*: the
      # prefix runs against the structural document *sdoc* (correct sibling
      # counts), the slot compound against the full *doc* (where alone slot
      # nodes exist), and a candidate survives when its host widget — the
      # structural node for the `data-uid` text before `::` — is a prefix match
      # (child combinator) or is-or-descends-from one (descendant combinator:
      # the `::slot` lowering inserts a descendant combinator, so
      # `List:last-child Scrollbar` also reaches scrollbars nested under the
      # matched ancestor, as the plain full-document path provides). The rule's
      # relational `:has` filters then apply, as in `matched_nodes`.
      private def self.slot_subject_nodes(sheet : Stylesheet, doc : HTML5::Node, sdoc : HTML5::Node, rule : Rule, split : Tuple(String, Char, String), cache : Hash(String, Array(HTML5::Node)), structural_cache : Hash(String, Array(HTML5::Node)), hosts : Hash(String, HTML5::Node)) : Array(HTML5::Node)
        prefix, comb, compound = split
        matched = structural_cache.fetch(prefix) do
          structural_cache[prefix] = select_nodes(sheet, sdoc, prefix)
        end
        return [] of HTML5::Node if matched.empty?
        prefix_set = matched.to_set
        candidates = cache.fetch(compound) do
          cache[compound] = select_nodes(sheet, doc, compound)
        end
        nodes = candidates.select do |node|
          next false unless key = node["data-uid"]?.try(&.val)
          next false unless sep = key.index("::")
          next false if key[(sep + 2)..].includes?(':')
          next false unless host = hosts[key[0, sep]]?
          prefix_set.includes?(host) || (comb == ' ' && descends_from?(host, prefix_set))
        end
        apply_relational_filters sheet, doc, rule, nodes, cache
      end

      # `data-uid -> node` over the structural document, for the slot-subject
      # split's host lookups. Iterative walk (hot-path convention).
      private def self.uid_node_index(doc : HTML5::Node) : Hash(String, HTML5::Node)
        index = {} of String => HTML5::Node
        stack = [doc]
        while node = stack.pop?
          node["data-uid"]?.try { |attr| index[attr.val] = node }
          child = node.first_child
          while child
            stack << child
            child = child.next_sibling
          end
        end
        index
      end

      # The set of nodes matching *qualifier* (an ancestor compound) that satisfy
      # its relational `:has(inner)`. The bare *qualifier* match is cached in
      # *cache* alongside the rule selectors.
      private def self.qualified_ancestors(sheet : Stylesheet, doc : HTML5::Node, qualifier : String, inner : String, cache : Hash(String, Array(HTML5::Node))) : Set(HTML5::Node)
        base = cache.fetch(qualifier) do
          cache[qualifier] = select_nodes(sheet, doc, qualifier)
        end
        set = Set(HTML5::Node).new
        base.each { |n| set << n if has_descendant?(sheet, n, inner) }
        set
      end

      # Whether *node* is a descendant of any node in *ancestors* (walking the
      # parent chain; `Set(HTML5::Node)` uses reference identity).
      private def self.descends_from?(node : HTML5::Node, ancestors : Set(HTML5::Node)) : Bool
        cur = node.parent
        while cur
          return true if ancestors.includes?(cur)
          cur = cur.parent
        end
        false
      end

      # `selection-*` property -> the standard property it maps to on the
      # selected state.
      SELECTION_PROPS = {
        "selection-color"            => "color",
        "selection-background-color" => "background-color",
      }

      # Added to a selection entry's source order so it sorts after — and thus
      # wins an equal-specificity tie against — the base `color`/`background-color`
      # folded onto the selected state. Larger than any real stylesheet's rule
      # count, so it only breaks ties, never reorders different specificities (a
      # higher-specificity explicit `:selected` rule still wins).
      SELECTION_ORDER_BIAS = 1_000_000

      # The selected-state entries a rule contributes via its `selection-*`
      # declarations (rewritten to `color`/`background-color`), or an empty array
      # when it has none.
      private def self.selection_entries(sheet : Stylesheet, index : Int32, rule : Rule, base_tier : Int32) : Array(Entry)
        # Entries are deterministic per `{rule, base_tier}` — compute once
        # and share across cascades (only ever `concat`-ed, never mutated).
        sheet.selection_entries_cache.fetch({index, base_tier}) do
          sheet.selection_entries_cache[{index, base_tier}] = build_selection_entries(rule, base_tier)
        end
      end

      private def self.build_selection_entries(rule : Rule, base_tier : Int32) : Array(Entry)
        # Cheap membership test first: most rules have no `selection-*`, so skip
        # without allocating a remap hash.
        has_normal = has_selection?(rule.declarations)
        has_important = has_selection?(rule.important)
        return EMPTY_ENTRIES unless has_normal || has_important
        order = (rule.order + SELECTION_ORDER_BIAS).to_i64
        entries = [] of Entry
        # `selection-*` styles the selected state, so — like a `:selected` rule —
        # an author-origin one sorts at `TIER_AUTHOR_STATE` (a default-origin one
        # stays at its sheet tier).
        entries << {state_tier(base_tier), rule.layer_rank, rule.specificity, order, remap_selection(rule.declarations)} if has_normal
        entries << {TIER_IMPORTANT, rule.layer_rank, rule.specificity, order, remap_selection(rule.important)} if has_important
        entries
      end

      # Whether *decls* carries any `selection-*` property.
      private def self.has_selection?(decls : Hash(String, String)) : Bool
        SELECTION_PROPS.each_key { |k| return true if decls.has_key?(k) }
        false
      end

      # Picks out the `selection-*` declarations from *decls*, keyed by the
      # standard property they map to. Only called once presence is confirmed,
      # so it never returns empty.
      private def self.remap_selection(decls : Hash(String, String)) : Hash(String, String)
        out = {} of String => String
        SELECTION_PROPS.each { |from, to| decls[from]?.try { |v| out[to] = v } }
        out
      end

      # The tier for a state/selection rule's *normal* declarations: an author
      # rule is lifted above the inline `@style` (`TIER_AUTHOR_STATE`) so a themed
      # highlight shows over an inline base color; a default/UA rule keeps its
      # sheet tier (so an author base rule still overrides it).
      private def self.state_tier(base_tier : Int32) : Int32
        case base_tier
        when TIER_AUTHOR then TIER_AUTHOR_STATE
        when TIER_WIDGET then TIER_WIDGET_STATE
        else                  base_tier
        end
      end

      # *entries* with each order component shifted by *bias* (see
      # `SHEET_ORDER_BIAS`); the cached array itself when unbiased.
      private def self.bias_entries(entries : Array(Entry), bias : Int64) : Array(Entry)
        return entries if bias == 0 || entries.empty?
        entries.map { |(tier, layer, spec, order, decls)| {tier, layer, spec, order + bias, decls} }
      end

      # Whether *rule*'s structural selector or relational conditions mention
      # any of *tokens* (textually, so a token that is a prefix of a longer
      # name is a conservative hit): the rules whose match set can differ
      # after those tokens changed on some node.
      private def self.rule_mentions?(rule : Rule, tokens : Set(String)) : Bool
        tokens.each do |token|
          return true if rule.selector.includes?(token)
          if has = rule.has
            return true if has.includes?(token)
          end
          rule.ancestor_has.try &.each do |(qualifier, inner)|
            return true if qualifier.includes?(token) || inner.includes?(token)
          end
        end
        false
      end

      # Whether the widget an index *key* maps to is in *scope* (a key of a
      # widget no longer in the index is not).
      private def self.in_scope?(index : Hash(String, Tuple(Widget, String?)), key : String, scope : Set(Widget)) : Bool
        target = index[key]?
        !target.nil? && scope.includes?(target[0])
      end

      # Whether the widget (or sub-element host) an index *key* maps to is
      # *owner* or one of its descendants.
      private def self.in_subtree?(index : Hash(String, Tuple(Widget, String?)), key : String, owner : Widget) : Bool
        target = index[key]?
        return false unless target
        w : Widget? = target[0]
        while w
          return true if w.same?(owner)
          w = w.parent
        end
        false
      end

      # The widget-uid part of an index key: everything before `::` in a
      # `uid::slot` sub-element key, or — allocation-free, and returning the very
      # same `String` — the whole of a plain widget key. (`String#partition`
      # would build a 3-tuple plus two throwaway strings for the same answer.)
      private def self.uid_of(key : String) : String
        (sep = key.index("::")) ? key[0, sep] : key
      end

      # When a state rule lands on a sub-element key (`uid::slot`), records the
      # same state under the *parent* uid so the parent's base rules fold into
      # that state's materialized style. A no-op for a top-level (`::`-free) key
      # — which `uid_of` reports by handing back *key* itself.
      private def self.mark_parent_stated(stated_keys : Hash(String, Set(WidgetState)), key : String, state : WidgetState) : Nil
        uid = uid_of(key)
        return if uid.same?(key)
        (stated_keys[uid] ||= Set(WidgetState).new) << state
      end

      # The cascade entries a rule contributes: its normal declarations at
      # *base_tier*, and its `!important` declarations at `TIER_IMPORTANT`.
      private def self.rule_entries(sheet : Stylesheet, index : Int32, rule : Rule, base_tier : Int32) : Array(Entry)
        # Entries are deterministic per `{rule, base_tier}` — compute once
        # and share across cascades (only ever `concat`-ed, never mutated).
        sheet.rule_entries_cache.fetch({index, base_tier}) do
          entries = [] of Entry
          order = rule.order.to_i64
          entries << {base_tier, rule.layer_rank, rule.specificity, order, rule.declarations} unless rule.declarations.empty?
          entries << {TIER_IMPORTANT, rule.layer_rank, rule.specificity, order, rule.important} unless rule.important.empty?
          sheet.rule_entries_cache[{index, base_tier}] = entries
        end
      end

      # Sort key: `{tier, layer_rank, specificity, order}`, ascending — the
      # winning declaration sorts last.
      #
      # `!important` *reverses* layer priority, per the CSS cascade: an
      # earlier-declared `@layer` beats a later one among important
      # declarations, and an unlayered important declaration is weakest of all
      # — the opposite of normal declarations. Negating `layer_rank` for the
      # important tier flips the otherwise-ascending order to match.
      private def self.entry_key(entry : Entry)
        layer = entry[0] == TIER_IMPORTANT ? -entry[1] : entry[1]
        {entry[0], layer, entry[2], entry[3]}
      end

      # Sorts *entries* into cascade order, in place.
      #
      # Guarded on `size > 1`: `Array#sort_by!` unconditionally heap-allocates
      # an intermediate `{element, key}` array before doing any work, even for
      # sizes 0 and 1 — and the great majority of touched (widget, state) pairs
      # carry exactly one entry, once per pair per cascade. The guard also keeps
      # the shared `EMPTY_ENTRIES` constant out of a mutating `sort_by!`.
      private def self.sort_entries!(entries : Array(Entry)) : Nil
        entries.sort_by! { |entry| entry_key entry } if entries.size > 1
      end

      # Resolves *value*'s `var(...)` references against *variables*, memoizing
      # in *resolved* (one entry per distinct value, valid for the whole
      # cascade). `var()`-free values cost only a hash lookup.
      private def self.resolve_var(value : String, variables : Hash(String, String), resolved : Hash(String, String)) : String
        resolved.fetch(value) { resolved[value] = Stylesheet.resolve_var(value, variables) }
      end

      # Folds *entries* onto *style* in place, in cascade order (so the winning
      # declaration applies last). `var(...)` is resolved against *variables*.
      #
      # The no-inline case of `apply_entries_with_inline`: with a `nil` inline
      # style its two loops cover the same entries in the same order and the
      # `fold_inline` step between them is skipped.
      private def self.apply_entries(style : Style, entries : Array(Entry), variables : Hash(String, String), resolved : Hash(String, String)) : Nil
        apply_entries_with_inline style, entries, variables, resolved, nil
      end

      # Like `apply_entries`, but interleaves the inline `@style` at
      # `TIER_INLINE`: entries below that tier (default + author) apply first,
      # then the inline style, then entries at/above it (`!important`). So inline
      # outranks normal author rules but `!important` outranks inline.
      private def self.apply_entries_with_inline(style : Style, entries : Array(Entry), variables : Hash(String, String), resolved : Hash(String, String), inline : Style?) : Nil
        sort_entries! entries
        i = 0
        while i < entries.size && entries[i][0] < TIER_INLINE
          apply_decls style, entries[i][4], variables, resolved
          i += 1
        end
        fold_inline style, inline if inline
        while i < entries.size
          apply_decls style, entries[i][4], variables, resolved
          i += 1
        end
      end

      private def self.apply_decls(style : Style, declarations : Hash(String, String), variables : Hash(String, String), resolved : Hash(String, String)) : Nil
        declarations.each do |property, value|
          Properties.apply(style, property, resolve_var(value, variables, resolved))
        end
      end

      # Applies geometry/layout declarations (width/height/position/text-align)
      # onto the widget itself, from *entries* in cascade order (last wins).
      # Already sorted by the caller.
      private def self.apply_geometry(widget : Widget, entries : Array(Entry), variables : Hash(String, String), resolved : Hash(String, String)) : Nil
        # `css_geometry_sync`: these writes are the cascade's own, so they must
        # not fold into the pristine snapshot as programmatic ones do.
        widget.css_geometry_sync do
          # The declarations configuring a layout engine wait until every
          # `display` has installed it, wherever the sheet lists them
          # relative to it.
          deferred = nil.as(Array(Tuple(String, String))?)
          entries.each do |entry|
            entry[4].each do |property, value|
              next unless Geometry.handles?(property)
              if Geometry.engine_property?(property)
                (deferred ||= [] of Tuple(String, String)) << {property, value}
                next
              end
              # Snapshot the pristine geometry before CSS first writes it, so the
              # reset pass can revert a rule that stops matching. Memoized.
              widget.capture_css_base_geometry
              Geometry.apply(widget, property, resolve_var(value, variables, resolved))
            end
          end
          if engine_decls = deferred
            engine_decls.each do |(property, value)|
              widget.capture_css_base_geometry
              Geometry.apply(widget, property, resolve_var(value, variables, resolved))
            end
          end
        end
      end

      # Applies a state rule's edge declarations (`top`/`left`/`right`/`bottom`)
      # as positional offsets onto the state's *style*, in cascade order (last
      # wins) — the non-`normal` counterpart of `apply_geometry`. *entries* are
      # the state rules' own, already sorted by the caller.
      private def self.apply_state_offsets(style : Style, entries : Array(Entry), variables : Hash(String, String), resolved : Hash(String, String)) : Nil
        entries.each do |entry|
          entry[4].each do |property, value|
            next unless Geometry.offset_property?(property)
            Geometry.apply_offset(style, property, resolve_var(value, variables, resolved))
          end
        end
      end

      # Folds an inline `@style`'s explicitly-set properties onto *style*. Each
      # property is copied only if the inline style `specified?` it — so inline
      # can switch a text attribute either on or off over a stylesheet.
      private def self.fold_inline(style : Style, inline : Style) : Nil
        # `nil`-signalled properties (no `specified_mask` bit) — folded by hand.
        style.fg = inline.fg if inline.specified?(:fg)
        style.bg = inline.bg if inline.specified?(:bg)
        style.opacity = inline.opacity if inline.specified?(:opacity)
        if inline.specified?(:tint)
          style.tint = inline.tint
          style.tint_alpha = inline.tint_alpha
        end
        style.gridline_color = inline.gridline_color if inline.specified?(:gridline_color)
        style.z_index = inline.z_index if inline.specified?(:z_index)
        style.background_image = inline.background_image if inline.specified?(:background_image)
        style.transitions = inline.transitions if inline.specified?(:transitions)
        style.animation = inline.animation if inline.specified?(:animation)
        style.offset_left = inline.offset_left if inline.specified?(:offset_left)
        style.offset_top = inline.offset_top if inline.specified?(:offset_top)
        style.offset_right = inline.offset_right if inline.specified?(:offset_right)
        style.offset_bottom = inline.offset_bottom if inline.specified?(:offset_bottom)
        style.glyph = inline.glyph if inline.specified?(:glyph)
        style.glyph_ascii = inline.glyph_ascii if inline.specified?(:glyph_ascii)
        style.glyph_unicode = inline.glyph_unicode if inline.specified?(:glyph_unicode)
        style.glyph_extended = inline.glyph_extended if inline.specified?(:glyph_extended)
        style.glyph_open = inline.glyph_open if inline.specified?(:glyph_open)
        style.glyph_close = inline.glyph_close if inline.specified?(:glyph_close)
        style.glyphs = inline.glyphs if inline.specified?(:glyphs)
        style.light = inline.light if inline.specified?(:light)
        # The look folds *before* the mask-tracked border/shadow below, so an
        # inline border/shadow tweak still lands on top of the look's bundle.
        style.look = inline.look if inline.specified?(:look)
        # Mask-tracked properties (text attributes, border/padding/margin/shadow,
        # fill chars, tabs, fill/draw_over_border). Uses `specified?` (not
        # `any?`), so inline can switch border/padding/margin/shadow off over a
        # stylesheet, not only on.
        inline.fold_specified_onto style
        # Nested sub-styles (header/cell/alternate/bar/…) copy wholesale;
        # otherwise the reset-and-recompute drops them, since no `Widget::slot`
        # sub-element rule restores an inline-only sub-style.
        style.fold_inline_sub_styles inline
      end

      # Yields each widget eligible to be reset/recomputed: every (main) widget
      # in the document index (`slot.nil?`), intersected with *scope* when
      # scoped. Filtering against the index guarantees the cascade only touches
      # *this* window's widgets — a `scope` could otherwise include a widget
      # that has since moved to another window (a stale dirty-subtree root).
      private def self.each_recompute_candidate(index, scope : Set(Widget)?, & : Widget ->) : Nil
        index.each_value do |(widget, slot)|
          next unless slot.nil?
          next unless scope.nil? || scope.includes?(widget)
          yield widget
        end
      end

      # Walks the widget tree (the shared pre-order `each_descendant` walker),
      # mapping each `data-uid` key (and each sub-element `uid::slot` key) back
      # to its `{widget, slot}`.
      private def self.index_tree(window : Window) : Hash(String, Tuple(Widget, String?))
        index = {} of String => Tuple(Widget, String?)
        window.each_descendant do |widget|
          uid = widget.uid_s
          index[uid] = {widget, nil}
          widget.css_sub_elements.each do |slot|
            index["#{uid}::#{slot}"] = {widget, slot}
          end
          widget.css_extra_slots.each do |slot|
            index["#{uid}::#{slot}"] = {widget, slot}
          end
        end
        index
      end

      # Inherits the classically-inherited properties — `color` (fg),
      # `font-weight` (bold), `font-style` (italic) and `tab-size` — down the
      # tree wherever a widget's normal style leaves them unset. Runs pre-order
      # so a parent's resolved value is available to children, and re-propagates
      # to grandchildren.
      #
      # Visibility is deliberately *not* inherited: a hidden parent already keeps
      # children off-window via its own `base_render`, so propagating `visible:
      # false` is redundant and goes stale — when the parent is re-shown, nothing
      # re-cascades the child, leaving it stuck invisible. Each widget owns its
      # visibility outright.
      private def self.inherit(window : Window) : Nil
        window.children.each { |child| inherit_into child, nil }
      end

      private def self.inherit_into(widget : Widget, parent : Style?) : Nil
        normal = widget.styles.normal
        if parent
          inherit_props normal, parent
          # An inherited value is stateless: it must reach every materialized
          # state, exactly as a stateless `color`/`font-*` rule does. Seeding
          # only `normal` would lose it whenever the widget enters a state with
          # its own rule — a field with a bg-only `:focus` rule would render
          # focused text in the terminal default fg. A lazily-falling-back state
          # shares the `normal` object, so `same?` skips it: it already sees the
          # value via `normal`.
          NON_NORMAL_STATES.each do |state|
            st = widget.styles[state]
            inherit_props st, parent unless st.same?(normal)
          end
        end
        widget.children.each { |child| inherit_into child, normal }
      end

      # Copies the classically-inherited properties from *parent* onto *style*
      # wherever *style* leaves them unset (so an explicit value always wins).
      private def self.inherit_props(style : Style, parent : Style) : Nil
        style.fg = parent.fg if !style.specified?(:fg) && parent.specified?(:fg)
        # A background is not inherited by default: only a `background-color:
        # inherit` declaration (`Style#bg_inherit?`) takes the parent's, and
        # only while nothing set one since. The walk is top-down, so a parent
        # that inherits in turn is already resolved here.
        style.bg = parent.bg if style.bg_inherit? && !style.specified?(:bg)
        # `background-color: transparent` (the `-1` sentinel) means, as in CSS
        # and Qt, that the widget paints no background of its own and the
        # parent's shows through. A widget's fill writes every cell of its box,
        # so there is no "no paint" here: the parent's computed background
        # stands in for the show-through. The parent is resolved first (the walk
        # is top-down), so a transparent chain ends at the first painted
        # ancestor, and a widget with nothing behind it — a child of the window,
        # visited with no parent — keeps `-1`, the terminal default. Without this
        # a Qt theme's `QMenu::item { background: transparent }` row paints the
        # terminal default over the menu's surface: dark rows on a dark terminal
        # under a light theme, with the theme's dark text on them.
        if style.bg == -1 && (surface = parent.bg) && surface != -1
          style.bg = surface
        end
        style.bold = parent.bold? if !style.specified?(:bold) && parent.specified?(:bold)
        style.italic = parent.italic? if !style.specified?(:italic) && parent.specified?(:italic)
        # `tab-size` and `tab-char` are inherited properties in CSS, so a
        # `Window { tab-size: 4 }` must reach the widgets that actually expand
        # tabs rather than stopping at the root.
        style.tab_size = parent.tab_size if !style.specified?(:tab_size) && parent.specified?(:tab_size)
        style.tab_char = parent.tab_char if !style.specified?(:tab_char) && parent.specified?(:tab_char)
      end

      # --- per-state style accessors -----------------------------------------

      # A fresh dup of the widget's pristine (pre-CSS) style for *state* — the
      # clean base declarations get applied onto.
      private def self.base_state_style(widget : Widget, state : WidgetState) : Style
        widget.css_base_styles[state].dup
      end

      private def self.get_state_style(widget : Widget, state : WidgetState) : Style
        widget.styles[state]
      end

      private def self.set_state_style(widget : Widget, state : WidgetState, style : Style) : Nil
        widget.styles[state] = style
      end
    end
  end
end
