# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      module XML
        # Nokogiri-shaped parse option flags. Only the knobs Moxml can
        # honour are acted on (strict/recover, noblanks); the rest are
        # carried so Nokogiri-style call sites and constants resolve, and
        # the migration guide lists which ones are inert.
        class ParseOptions
          STRICT = 0
          RECOVER = 1
          NOENT = 2
          DTDLOAD = 4
          DTDATTR = 8
          DTDVALID = 16
          NOERROR = 32
          NOWARNING = 64
          PEDANTIC = 128
          NOBLANKS = 256
          SAX1 = 512
          XINCLUDE = 1024
          NONET = 2048
          NODICT = 4096
          NSCLEAN = 8192
          NOCDATA = 16_384
          NOXINCNODE = 32_768
          COMPACT = 65_536
          OLD10 = 131_072
          NOBASEFIX = 262_144
          HUGE = 524_288
          BIG_LINES = 4_194_304

          DEFAULT_XML = 4_196_353
          DEFAULT_HTML = 4_196_449
          DEFAULT_XSLT = 4_212_751
          DEFAULT_SCHEMA = 4_196_352

          FLAGS = {
            recover: RECOVER, noent: NOENT, dtdload: DTDLOAD,
            dtdattr: DTDATTR, dtdvalid: DTDVALID, noerror: NOERROR,
            nowarning: NOWARNING, pedantic: PEDANTIC, noblanks: NOBLANKS,
            sax1: SAX1, xinclude: XINCLUDE, nonet: NONET, nodict: NODICT,
            nsclean: NSCLEAN, nocdata: NOCDATA, noxincnode: NOXINCNODE,
            compact: COMPACT, old10: OLD10, nobasefix: NOBASEFIX,
            huge: HUGE, big_lines: BIG_LINES
          }.freeze

          attr_reader :options

          # Coerce a Nokogiri-style options argument plus keyword
          # overrides into a ParseOptions instance.
          def self.coerce(value, overrides = {}, default = DEFAULT_XML)
            options =
              case value
              when nil
                new(default)
              when ParseOptions
                new(value.options)
              when Integer
                new(value)
              when Hash
                new(default).tap { |result| apply_hash(result, value) }
              else
                raise ArgumentError,
                      "expected a ParseOptions, Integer, Hash, or nil " \
                      "(got #{value.class})"
              end
            apply_hash(options, overrides)
            options
          end

          def self.apply_hash(options, hash)
            hash.each do |key, value|
              key = key.to_sym
              if key == :strict
                value ? options.strict : options.recover
              elsif FLAGS.key?(key)
                if value
                  options.public_send(key)
                else
                  options.public_send(:"no#{key}")
                end
              else
                raise UnsupportedError,
                      "unsupported parse option #{key.inspect}"
              end
            end
            options
          end

          def initialize(options = DEFAULT_XML)
            @options =
              case options
              when ParseOptions then options.options
              when Integer then options
              when nil then DEFAULT_XML
              else
                raise ArgumentError,
                      "expected Integer parse options (got #{options.class})"
              end
          end

          FLAGS.each_key do |name|
            define_method(name) do
              @options |= FLAGS.fetch(name)
              self
            end

            define_method(:"no#{name}") do
              @options &= ~FLAGS.fetch(name)
              self
            end

            define_method(:"#{name}?") do
              @options.anybits?(FLAGS.fetch(name))
            end
          end

          # Nokogiri's #strict clears the RECOVER flag (leaving the rest
          # of the flag set intact).
          def strict
            @options &= ~RECOVER
            self
          end

          def strict?
            @options.nobits?(RECOVER)
          end

          def to_i
            @options
          end

          def ==(other)
            other.is_a?(ParseOptions) && options == other.options
          end
        end
      end
    end
  end
end
