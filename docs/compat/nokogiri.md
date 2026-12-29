# Nokogiri compatibility layer

`Moxml::Compat::Nokogiri` is an opt-in drop-in shim over Moxml. It
provides the most commonly used `Nokogiri::XML` / `Nokogiri::HTML` entry
points and document/node/NodeSet API on top of Moxml's parser and
serializer, so code written against Nokogiri can move to Moxml without
depending on the `nokogiri` gem (or its libxml2 C extension).

The shim is honest about boundaries: Nokogiri behaviours Moxml cannot
reproduce faithfully raise `Moxml::Compat::Nokogiri::UnsupportedError`
rather than silently returning different results. Every difference is
listed in [Differences and unsupported behaviour](#differences-and-unsupported-behaviour).

## Requiring and installing

```ruby
# Doc replacement: defines a top-level `Nokogiri` constant
require "moxml/compat/nokogiri"

doc = Nokogiri::XML("<feed/>")
```

Requiring `moxml/compat/nokogiri` does two things:

1. Loads `Moxml::Compat::Nokogiri` (the shim's files under
   `lib/moxml/compat/` are autoloaded lazily; `require "moxml"` alone
   never loads the shim or installs a top-level constant).
2. Calls `Moxml::Compat::Nokogiri.install!`, which sets the top-level
   `::Nokogiri` constant to the shim **only when `::Nokogiri` is not
   already defined**.

### Coexisting with the real nokogiri gem

The shim never overwrites a loaded `Nokogiri`:

```ruby
require "nokogiri"                    # real gem owns ::Nokogiri
require "moxml/compat/nokogiri"       # loads the shim, leaves ::Nokogiri alone

Moxml::Compat::Nokogiri.installed?    # => false
Moxml::Compat::Nokogiri.install!      # => false (does not clobber)

# Use the shim explicitly through its namespace:
doc = Moxml::Compat::Nokogiri::XML("<feed/>")
```

If the real gem is not needed, require the shim before (or instead of)
`nokogiri`; the top-level constant is then the shim:

```ruby
require "moxml/compat/nokogiri"
Nokogiri::XML("<feed/>")              # shim
Moxml::Compat::Nokogiri.installed?    # => true
```

`Moxml::Compat::Nokogiri.install!` returns `true` when the shim owns
`::Nokogiri` and `false` when another `Nokogiri` is loaded. Because Ruby
constants cannot hold two implementations of the same name at once, the
real `nokogiri` gem (including Moxml's internal `:nokogiri` adapter)
cannot be loaded into a process where the shim is installed as
`::Nokogiri`. In that situation the shim raises `UnsupportedError` with
a clear message instead of letting the real gem fail with a superclass
mismatch; load the real gem first, or pick another Moxml adapter for the
shim.

### Choosing the Moxml adapter

The shim uses Moxml's configured default adapter unless you pin one:

```ruby
Moxml::Compat::Nokogiri.adapter = :leptris  # or :rexml, :nokogiri, ...
```

`:nokogiri` is only usable while the shim is *not* installed as
`::Nokogiri` (i.e. after the real gem has been loaded). `:rexml` supports
XML parsing/serialization but not HTML parsing.

## Covered API

### Entry points

| Nokogiri | Shim behaviour |
| --- | --- |
| `Nokogiri::XML(source, url = nil, encoding = nil, options = nil) { \|config\| ... }` | Parses XML with Nokogiri's **recovery-by-default** semantics (non-strict unless `config.strict` / `STRICT`). Returns an `XML::Document`. `source` may be a `String` or `IO`. |
| `Nokogiri::XML.parse(...)` | Same as `Nokogiri::XML(...)`. |
| `Nokogiri::XML::Document.parse(...)` | Same as `Nokogiri::XML(...)`. |
| `Nokogiri::HTML(html, url = nil, encoding = nil, options = nil) { \|config\| ... }` | Parses HTML through Moxml's HTML parser in `mode: :html4` (the libxml2/Nokogiri-shaped DOM). Returns an `HTML::Document`. |
| `Nokogiri::HTML.parse(...)` | Same as `Nokogiri::HTML(...)`. |
| `Nokogiri::HTML::Document.parse(...)` | Same as `Nokogiri::HTML(...)`. |
| `Nokogiri::XML::Document.new` | Empty document. |
| `Nokogiri::XML::Node.new(name, document)` | Mints an element in `document`. |
| `Nokogiri::XML::ParseOptions` | Constants and flag methods (`strict`, `recover`, `noblanks`, `nonet`, `huge`, ...). `strict?` / `recover?` drive the parser. |
| `Nokogiri::XML::Node::SaveOptions` | Constants only (`DEFAULT_XML`, `NO_DECLARATION`, `AS_XML`, `AS_HTML`, ...); see `#to_xml`. |

The shim exports these classes/constants under
`Moxml::Compat::Nokogiri` (`XML::Document`, `XML::Element`, `XML::Node`,
`XML::Text`, `XML::Comment`, `XML::CData`, `XML::ProcessingInstruction`,
`XML::Attribute`, `XML::NodeSet`, `XML::SyntaxError`,
`XML::ParseOptions`, `HTML::Document`, `UnsupportedError`). They are the
same objects when the shim is installed as `::Nokogiri`.

### Document

| Method | Notes |
| --- | --- |
| `#root`, `#root=` | Root element wrapper (`nil` when empty). |
| `#errors` | `Array` of `XML::SyntaxError` (empty when the parse was clean). |
| `#at_css`, `#css`, `#at_xpath`, `#xpath`, `#search`, `#at` | Selection; see [Selection](#selection). |
| `#to_xml`, `#to_s`, `#serialize` | Moxml serialization options (`indent:`, `declaration:`, `encoding:`, ...); `save_with:` map below. |
| `#to_html`, `#to_xhtml` | Document-level HTML serialization. |
| `#create_element(name, content = nil)` | Wrapper for the new element. |
| `#create_text_node` / `#create_text`, `#create_comment`, `#create_cdata`, `#create_processing_instruction` | New node wrappers owned by this document. |
| `#children`, `#element_children` / `#elements`, `#text`, `#content`, `#blank?`, `#document?`, `#html?` | Standard node surface. |
| `#base_uri`, `#url` | Parsed URI. |
| `#to_moxml` | Escape hatch: the underlying `Moxml::Document`. |

### Node / Element / Text / Comment / CData / ProcessingInstruction

| Method | Notes |
| --- | --- |
| `#name`, `#name=` | Element name; `name=` also renames a processing instruction target. |
| `#text`, `#inner_text`, `#content`, `#content=` | Element text is concatenated descendant text; text/comment/CDATA/PI answer their content. |
| `#[]`, `#[]=`, `#attr`, `#get_attribute`, `#set_attribute`, `#remove_attribute` | Attribute read/write; values are strings; `node["x"] = nil` stores an empty value like Nokogiri. |
| `#attributes` | `Hash` of attribute name (local name, as Nokogiri) to `XML::Attribute`. |
| `#attribute_nodes`, `#attribute_with_ns`, `#keys`, `#values` | Attribute list / namespace lookup. |
| `#children`, `#element_children` / `#elements`, `#first_element_child`, `#last_element_child` | Child wrappers as `XML::NodeSet`. |
| `#parent`, `#next_sibling`, `#previous_sibling`, `#document` | Tree navigation (wrappers). |
| `#at_css`, `#css`, `#at_xpath`, `#xpath`, `#search`, `#at` | Selection; see [Selection](#selection). |
| `#to_xml`, `#to_s`, `#serialize`, `#to_str` | Serialization; `#to_str` returns text. |
| `#add_child(node)` | Accepts a shim `Node`, `NodeSet`, markup `String`, or `Moxml::Node`. Returns the appended node for a `Node`, the same `NodeSet` for a `NodeSet`, and a new `NodeSet` of appended nodes for markup — matching Nokogiri. |
| `#remove` / `#unlink` | Detach and return `self`. |
| `#blank?`, `#nil?` | `nil?` is Ruby's normal `Object#nil?` (`false` on a node); missing selections are real `nil`. |
| `#element?`, `#text?`, `#comment?`, `#cdata?`, `#processing_instruction?`, `#document?` | Node type predicates. |
| `#each` | Enumerates child wrappers. |
| `#==` | Underlying Moxml node equality. |
| `#to_moxml` | Escape hatch: the underlying `Moxml::Node`. |

`XML::Attribute` adds `#value`, `#value=`, `#node_name`, `#qualified_name`,
and overrides `#to_s` to return the value (Nokogiri's `Attr#to_s`).
`XML::Text`, `XML::Comment`, `XML::CData`,
`XML::ProcessingInstruction`, and `XML::Element` are Node subclasses
selected by node type so `is_a?` checks work.

### NodeSet

| Method | Notes |
| --- | --- |
| `#length` / `#size`, `#empty?`, `#each`, `#[]`, `#first`, `#last`, `#to_a` / `#to_ary` | `first(n)` / `last(n)` return arrays. Slices (`[0..1]`) return a `NodeSet`. |
| `#text` / `#inner_text` | Concatenated text of the members. |
| `#css`, `#at_css`, `#xpath`, `#at_xpath`, `#search`, `#at` | Evaluated over every member, results concatenated. |
| `#children` | Concatenated children of every member. |
| `#remove` | Removes every member; returns `self`. |
| `#to_xml`, `#to_s` | Concatenated member serialization. |
| `#<<` / `#push`, `#to_moxml` | Append a node; escape hatch to `Moxml::NodeSet`. |
| `Enumerable` | `map`, `select`, `include?`, etc. work on member wrappers. |

### Selection

- `xpath(expression, namespaces = nil)` accepts a namespaces hash with
  `prefix => URI` entries, e.g.
  `doc.xpath("//atom:entry", "atom" => "http://www.w3.org/2005/Atom")`.
  Scalars (`count(...)`, `string(...)`, booleans) are returned unwrapped.
- `css(*selectors)` matches **unprefixed type selectors by local name**,
  matching Nokogiri's CSS semantics on namespaced XML (`doc.css("entry")`
  finds `<entry xmlns="http://www.w3.org/2005/Atom"/>`). This is a shim
  translation (`Moxml::Css.to_xpath(..., local_names: true)`); Moxml's
  own `Node#css` keeps strict XPath namespace semantics.
- `search(expression, namespaces = nil)` / `at(...)` use Nokogiri's
  detection rule (`./`, `/`, `..`, `.` start an XPath; anything else is
  treated as CSS).
- Multiple CSS selectors (`css("p", "b")`) form a union, as in Nokogiri.

## Error handling

- Parsing is **recover-by-default** like Nokogiri: malformed XML returns
  a document whose `#errors` lists `XML::SyntaxError` objects
  (`message`, `line`, `column`, `level`, `to_s == message`) and whose
  tree contains whatever Moxml's parser recovered.
- Strict parsing raises `Moxml::Compat::Nokogiri::XML::SyntaxError`:
  by block (`Nokogiri::XML(xml) { |c| c.strict }`), by option
  (`Nokogiri::XML(xml, nil, nil, Nokogiri::XML::ParseOptions::STRICT)`),
  or by keyword (`Nokogiri::XML(xml, strict: true)`).
- `XML::SyntaxError` subclasses `Moxml::ParseError`, so code rescuing
  either `Nokogiri::XML::SyntaxError` or `Moxml::ParseError` catches it.
- Error details come from Moxml's adapter diagnostics:
  `parse_errors` strings plus `parse_diagnostics` records, deduplicated.
  `line` and `column` are populated when the adapter supplies them (the
  internal `:nokogiri` adapter always does, parsing libxml2-style
  `line:column: LEVEL: message` diagnostics; leptris recover
  diagnostics may carry `nil` line/column).
- HTML parsing never raises for malformed markup because Moxml's HTML
  parser is recover-only. Asking for `config.strict` on HTML raises
  `UnsupportedError` rather than pretending to honour it.
- `UnsupportedError` is also raised for unsupported CSS selectors,
  non-UTF-8 explicit encodings, `AS_HTML` save flags, and unknown parse
  options — the shim never silently ignores a request it cannot honour.

## Differences and unsupported behaviour

| Area | Nokogiri | Shim |
| --- | --- | --- |
| Namespace-prefixed CSS (`atom\|entry`, `*\|title`) | Supported (with namespace registration) | Raises `UnsupportedError`; Moxml's CSS translator would silently mis-match these. Use `xpath` with a namespace hash. |
| CSS pseudos beyond Moxml's set (`:contains`, `:nth-of-type`, ...) | libxml2 CSS | Raises `UnsupportedError`. Moxml supports type/universal, `#id`, `.class`, attribute selectors, combinators, `:first-child`, `:last-child`, `:nth-child`, `:not(simple)`, comma unions. |
| `node.to_html` | Serializes any node as HTML | Raises `UnsupportedError`; use `Document#to_html`. |
| `HTML` parsing | libxml2 HTML4 parser | Moxml `parse_html(mode: :html4)`. Pass `mode: :whatwg` (a shim extension) to request Moxml's WHATWG HTML5 tree builder. |
| HTML strict parsing | Supported | Raises `UnsupportedError`. |
| `to_xml` XML declaration | `Document#to_xml` always emits a declaration unless `NO_DECLARATION` | Moxml preserves the source's declaration state by default. Use `declaration: true/false` or `save_with: SaveOptions::DEFAULT_XML` / `NO_DECLARATION` to pin it. |
| Empty elements | `<a/>` | Shim defaults `expand_empty: false` so output matches Nokogiri; pass `expand_empty: true` to expand to `<a></a>`. |
| `to_xml(save_with:)` | Full libxml2 save flag set | `NO_DECLARATION` and `AS_XML` are honoured; `AS_HTML` (without `AS_XML`) raises `UnsupportedError`; other formatting bits are inert. |
| Serializer indentation | libxml2 FORMAT | Moxml adapter default; pass `indent:` (for example `indent: 0` for compact output) for deterministic bytes. |
| Explicit `encoding` argument | Transcodes/declares | UTF-8/ASCII spellings are accepted; any other explicit encoding raises `UnsupportedError`. Encode the source to UTF-8 or declare the encoding in the XML declaration. |
| `doc.xpath("name")` relative name tests | Document-context XPath | Moxml rewrites relative name tests to descendant-or-self (`//name`), matching Moxml's `Document#xpath`. Use explicit paths or CSS if you need strict Nokogiri semantics. |
| Entity behaviour | libxml2 entity settings | Follows Moxml's entity configuration (`Moxml::Config`), including `ParseOptions` `noent` being inert. |
| `node.attributes` keys | Local attribute names | Same local-name keys. Prefixed attributes are reachable via `attribute_nodes` / `attribute_with_ns` (and `qualified_name` on the attribute wrapper). |
| `node.attributes` class | `Hash` | `Hash` of `XML::Attribute` wrappers. |
| `doc.errors` on leptris recover paths | libxml2 diagnostics | Moxml `parse_diagnostics` records; `line`/`column` may be `nil` when the adapter does not report them. |
| `Nokogiri::XML::Builder`, `Nokogiri::XML::SAX`, `Nokogiri::XSLT`, `Nokogiri::XML::Schema`, `Nokogiri::HTML5`, `Nokogiri::XML::DocumentFragment`, CSS selectors returning NodeSet builder internals | Present | Not provided by the shim. Use `Moxml::Builder`, `Moxml::SAX`, `Moxml::XSLT`, `Moxml::XSD`, `Moxml::Context#parse_html(mode: :whatwg)`, `Moxml::Context#parse_fragment`. |
| Adapter `:nokogiri` while installed as `::Nokogiri` | N/A | Raises `UnsupportedError` (the real gem cannot load next to the shim constant). |
| `Nokogiri::XML::Node#to_html`, `NodeSet#to_html`, `NodeSet` set algebra (`+`, `-`, `&`, `\|`), `next=`/`previous=`/`add_next_sibling`/`add_previous_sibling` | Present | Not implemented by the shim. Use Moxml's native API through `#to_moxml`. |

## Side-by-side usage

### Parse and navigate

```ruby
# Nokogiri
doc = Nokogiri::XML(xml)
doc.root.name                      # => "feed"
doc.at_css("entry")["id"]          # => "e1"
doc.css("entry title").map(&:text) # => ["One", "Two"]
```

```ruby
# Moxml compat shim
require "moxml/compat/nokogiri"

doc = Nokogiri::XML(xml)
doc.root.name                      # => "feed"
doc.at_css("entry")["id"]          # => "e1"
doc.css("entry title").map(&:text) # => ["One", "Two"]
```

### Namespaced documents

```ruby
atom = <<~XML
  <feed xmlns="http://www.w3.org/2005/Atom"
        xmlns:dc="http://purl.org/dc/elements/1.1/">
    <entry id="e1"><title>One</title><dc:creator>Ada</dc:creator></entry>
  </feed>
XML

doc = Nokogiri::XML(atom)
doc.css("entry").map { |node| node["id"] }        # => ["e1"]

ns = { "atom" => "http://www.w3.org/2005/Atom" }
doc.xpath("//atom:entry", ns).map { |n| n["id"] } # => ["e1"]

dc = { "dc" => "http://purl.org/dc/elements/1.1/" }
doc.at_xpath("//dc:creator", dc).text             # => "Ada"

doc.css("atom|entry")                             # raises UnsupportedError
```

### Build and serialize

```ruby
doc  = Nokogiri::XML::Document.new
root = doc.create_element("catalog")
root["version"] = "1"
doc.root = root

item = doc.create_element("item", "Widget")
item.set_attribute("sku", "A-1")
root.add_child(item)
root.add_child(doc.create_comment("generated"))

doc.to_xml
# => "<catalog version=\"1\">\n  <item sku=\"A-1\">Widget</item>\n  <!--generated-->\n</catalog>\n"
```

### Errors

```ruby
doc = Nokogiri::XML("<root><a></root>")
doc.errors
# => [#<Moxml::Compat::Nokogiri::XML::SyntaxError 1:17: FATAL: ...>]
doc.errors.first.message
# => "1:17: FATAL: Opening and ending tag mismatch: a line 1 and root"
doc.errors.first.line    # => 1
doc.errors.first.column  # => 17

Nokogiri::XML("<root><a></root>") { |config| config.strict }
# raises Moxml::Compat::Nokogiri::XML::SyntaxError
```

### HTML

```ruby
doc = Nokogiri::HTML("<p>hi<br>x")
doc.root.name              # => "html"
doc.at_css("p").text       # => "hix"
doc.to_html                # => "<html><body><p>hi<br>x</p></body></html>\n"

# Moxml's WHATWG tree builder (shim extension):
Nokogiri::HTML("<p>hi", mode: :whatwg).root.name # => "html"
```

## Migration checklist

1. Replace `require "nokogiri"` with `require "moxml/compat/nokogiri"`
   (or keep both and call `Moxml::Compat::Nokogiri` explicitly).
2. Search for APIs in the unsupported table and rewrite them with Moxml
   natives (`Moxml::Builder`, `Moxml::SAX`, `Moxml::XSLT`, `Moxml::XSD`)
   or explicit XPath.
3. Replace namespace-prefixed CSS with `xpath(..., "prefix" => uri)`.
4. If you relied on `save_with` formatting flags, use Moxml serializer
   options (`indent:`, `declaration:`, `encoding:`, `expand_empty:`) or
   assert on the adapter you run in.
5. Review `doc.errors` handling: recover-mode diagnostics still surface,
   but `line`/`column` availability depends on the Moxml adapter.
6. Run your suite, then switch to `Moxml.parse` / `Moxml::Document` and
   drop the shim if the full Moxml API is a better fit.
