defmodule ExtFit.EncodeRoundtripTest do
  use ExUnit.Case, async: true

  alias ExtFit.ByteDiff
  alias ExtFit.Encode

  @covered ~w(
    avg-speed.fit
    compressed-speed-distance.fit
    antfs-dump.63.fit
    garmin-fr935-cr.fit
    DeveloperData.fit
    coros-pace-2-cycling-misaligned-fields.fit
  )

  # The fixtures that do not decode `{:ok, _}` under the default options. The roundtrip suites skip
  # them, so a fixture appearing here by accident would silently shrink their coverage.
  @not_decoded ~w(
    invalid/activity-settings-corruptheader.fit
    invalid/activity-settings-nodata.fit
    invalid/activity-unexpected-eof.fit
    strava-android-app-201.10-b1218918.fit
  )

  test "only the pinned fixtures are left out of the decoded fixtures" do
    decoded = Enum.map(ExtFit.Fixtures.decoded(), & &1.name)
    all = Enum.map(ExtFit.Fixtures.paths(), &Path.relative_to(&1, ExtFit.Fixtures.dir()))

    assert Enum.sort(all -- decoded) == @not_decoded
  end

  test "every decoded fixture encodes to its input bytes" do
    assert roundtrip_failures(ExtFit.Fixtures.decoded()) == []
  end

  for opts <- [[expand_components: false, processors: []], [verify_crc: false]] do
    test "every fixture decoded with #{inspect(opts)} encodes to its input bytes" do
      assert roundtrip_failures(ExtFit.Fixtures.decoded(unquote(opts))) == []
    end
  end

  test "the fixtures with the special framing decode, so the roundtrip covers them" do
    for name <- @covered, do: assert(%{records: [_ | _]} = ExtFit.Fixtures.decoded!(name))
  end

  defp roundtrip_failures(decoded) do
    for %{name: name, input: input, records: records} <- decoded,
        message = roundtrip_failure(name, input, records),
        do: message
  end

  defp roundtrip_failure(name, input, records) do
    case Encode.encode(records) do
      {:ok, ^input} -> nil
      {:ok, output} -> "#{name}: #{ByteDiff.first_difference(input, output, records)}"
      {:error, reason} -> "#{name}: #{inspect(reason)}"
    end
  end
end
