defmodule ExtFit.ManifestSourceTest do
  use ExUnit.Case, async: true

  alias ExtFit.ManifestSource

  describe "integer/1" do
    test "leaves numbers below 10_000 without underscores, like the formatter" do
      assert ManifestSource.integer(0) == "0"
      assert ManifestSource.integer(9_999) == "9999"
    end

    test "groups numbers of five digits or more by thousands" do
      assert ManifestSource.integer(10_000) == "10_000"
      assert ManifestSource.integer(100_000) == "100_000"
      assert ManifestSource.integer(1_234_567) == "1_234_567"
    end
  end
end
