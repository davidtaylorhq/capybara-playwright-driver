module Capybara
  module Playwright
    # Locator-backed driver node. Used when the driver is initialized with
    # `use_locators: true`. Wraps a `Playwright::Locator` instead of a
    # `Playwright::ElementHandle`, so each action re-resolves the selector at
    # call time. That gives us Playwright's built-in auto-waiting and
    # detached-element retry behavior.
    #
    # The bulk of the Capybara::Driver::Node API is reused from the parent
    # `Node` class — `Locator` exposes the same method names as `ElementHandle`
    # for click, fill, type, press, hover, focus, evaluate, evaluate_handle,
    # get_attribute, check, uncheck, set_input_files, select_option, dblclick,
    # bounding_box, etc. Only the methods below need overrides because they
    # call APIs that exist on `ElementHandle` but not `Locator`
    # (`query_selector`, `query_selector_all`, `get_property`, `enabled?`),
    # or because the locator equivalent is more idiomatic.
    class LocatorNode < Node
      # Patterns identifying transient/stale conditions that should make
      # Capybara retry the find (which it does for StaleReferenceError, see
      # Driver#invalid_element_errors) rather than propagate.
      STALE_ERROR_PATTERNS = [
        /Element is not attached to the DOM/,
        /Execution context was destroyed/,
        /Cannot find context with specified id/,
        /Unable to adopt element handle/,
        /adoptNode/,
        /Shadow DOM element - no XPath/,
        /Timeout .* exceeded/,
      ].freeze

      def initialize(driver, internal_logger, page, element, read_timeout: nil)
        super(driver, internal_logger, page, element)
        # When set, read methods (visible?, text, value, etc.) materialize the
        # locator into an ElementHandle with this timeout (ms) before reading.
        # Used for nodes returned by find_css/find_xpath: those wrap
        # `parent_locator.nth(i)` which is a forward-reference, not a snapshot
        # — if the i-th match has gone away, we want to fail fast and let
        # Capybara retry the find rather than wait the full default timeout.
        # Actions (click/fill/etc.) bypass this, so they keep full auto-wait.
        @read_timeout = read_timeout
      end

      # When @read_timeout is set, materialize the locator into a stable
      # ElementHandle for the duration of the block. This gives reads
      # snapshot semantics (matching the original ElementHandle-based driver)
      # and translates resolution failures to StaleReferenceError so Capybara
      # retries the outer find_css. When @read_timeout is nil, fall through
      # to the locator's normal auto-waiting behavior.
      private def assert_element_not_stale(&block)
        return block.call unless @read_timeout && @element.is_a?(::Playwright::Locator)

        original = @element
        begin
          @element = original.element_handle(timeout: @read_timeout)
        rescue ::Playwright::Error => err
          raise StaleReferenceError.new(err)
        end
        begin
          block.call
        rescue ::Playwright::Error => err
          raise StaleReferenceError.new(err) if STALE_ERROR_PATTERNS.any? { |p| err.message =~ p }
          raise
        ensure
          @element = original
        end
      end

      private def property(name)
        @element.evaluate(<<~JS, arg: name)
          (el, name) => {
            const v = el[name];
            return ['object', 'function'].includes(typeof v) ? null : v;
          }
        JS
      end

      def value
        if tag_name == 'select' && @element.evaluate('el => el.multiple')
          @element.locator('option:checked').evaluate_all('els => els.map(o => o.value)')
        else
          @element.evaluate('el => el.value')
        end
      end

      private def parent_select_element
        @element.locator('xpath=ancestor::select')
      end

      def select_option
        return false if disabled?

        select_element = parent_select_element
        if select_element.evaluate('el => el.multiple')
          existing = select_element.locator('option:checked').evaluate_all('els => els.map(o => o.value)')
          new_value = @element.evaluate('el => el.value')
          select_element.select_option(value: existing + [new_value], timeout: capybara_default_wait_time)
        else
          select_element.select_option(element: @element.element_handle, timeout: capybara_default_wait_time)
        end
      end

      def obscured?
        @element.element_handle.capybara_obscured?
      end

      def ==(other)
        return false unless other.is_a?(Node)
        other_native =
          case other.send(:element)
          when ::Playwright::Locator then other.send(:element).element_handle
          else other.send(:element)
          end
        @element.evaluate('(self, other) => self == other', arg: other_native)
      end

      def find_xpath(query, **options)
        locator_children(@element.locator("xpath=#{query}"))
      end

      def find_css(query, **options)
        locator_children(@element.locator(query))
      end

      private def locator_children(locator)
        n = locator.count
        return [] if n == 0
        n.times.map do |i|
          LocatorNode.new(@driver, @internal_logger, @page, locator.nth(i), read_timeout: 500)
        end
      end
    end
  end
end
