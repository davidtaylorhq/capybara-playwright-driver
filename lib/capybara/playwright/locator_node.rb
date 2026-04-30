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
      # Locators auto-recover from detached elements on every call, so the
      # explicit staleness ping that the handle-based Node does is unnecessary
      # — and harmful, because translating Playwright errors to
      # StaleReferenceError would make Capybara give up rather than let the
      # Locator's own auto-wait retry.
      private def assert_element_not_stale(&block)
        block.call
      end

      private def property(name)
        @element.evaluate(<<~JS)
          el => {
            const v = el[#{name.to_json}];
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
        n.times.map { |i| LocatorNode.new(@driver, @internal_logger, @page, locator.nth(i)) }
      end
    end
  end
end
