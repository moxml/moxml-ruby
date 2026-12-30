# frozen_string_literal: true

module Moxml
  module Catalog
    # Process-level cache of parsed catalog documents, keyed by their
    # resolved location. A file-backed entry is valid only while the
    # file's stat fingerprint (realpath, inode, size, mtime, ctime) is
    # unchanged, so editing a catalog file on disk is picked up on the
    # next resolution without an explicit reset. Remote catalogs are
    # not cached globally (their content has no local stat identity).
    #
    # Storage is per-Ractor when Ractor-local storage is available so
    # a worker Ractor never touches an unshareable class ivar.
    module Cache
      STORE_KEY = :__moxml_catalog_cache__
      private_constant :STORE_KEY

      class << self
        def fetch(location)
          fingerprint = fingerprint_for(location)
          return yield if fingerprint == :volatile

          state = state_store
          state[:mutex].synchronize do
            hit = state[:store][location]
            return hit[1] if hit && hit[0] == fingerprint

            value = yield
            state[:store][location] = [fingerprint, value]
            value
          end
        end

        # Drops every cached catalog document (tests and long-lived
        # processes that replace catalog files in place).
        def clear!
          state = state_store
          state[:mutex].synchronize { state[:store].clear }
          nil
        end
        alias reset! clear!

        # Number of catalog locations currently cached (valid or not).
        def size
          state = state_store
          state[:mutex].synchronize { state[:store].size }
        end

        private

        def state_store
          if Moxml::RactorLocal.available?
            Moxml::RactorLocal.fetch(STORE_KEY) do
              { store: {}, mutex: Mutex.new }
            end
          else
            @state_store ||= { store: {}, mutex: Mutex.new }
          end
        end

        def fingerprint_for(location)
          if URIUtils.has_scheme?(location) && !URIUtils.file_uri?(location)
            return :volatile
          end

          path = URIUtils.to_path(location)
          return :volatile unless path

          stat = File.stat(path)
          [stat.ino, stat.size, stat.mtime.to_r, stat.ctime.to_r,
           begin
             File.realpath(path)
           rescue StandardError
             path
           end]
        rescue StandardError
          :missing
        end
      end
    end
  end
end
