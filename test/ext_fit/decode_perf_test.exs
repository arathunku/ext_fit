defmodule ExtFit.DecodePerfTest do
  # Decoding must not get noticeably more expensive in CPU (reductions) or memory (allocation, peak
  # heap) than the baseline in test/support/decode_perf_baseline.exs. The measurements must not compete
  # with other tests for the scheduler and the allocator, hence `async: false`.
  use ExUnit.Case, async: false

  alias ExtFit.DecodePerf

  @versions %{otp: "28", elixir: "1.20"}

  defp baseline(overrides \\ %{}) do
    metrics = Map.merge(%{reductions: 1_000_000, allocated_words: 2_000_000, peak_heap_words: 100_000}, overrides)
    %{versions: @versions, fixtures: %{"a.fit" => metrics}}
  end

  defp actual(overrides) do
    %{"a.fit" => Map.merge(%{reductions: 1_000_000, allocated_words: 2_000_000, peak_heap_words: 100_000}, overrides)}
  end

  describe "measure/1" do
    test "runs the function four times, a warmup and a measured run for the heap and for the reductions" do
      parent = self()
      DecodePerf.measure(fn -> send(parent, :ran) end)

      for _ <- 1..4, do: assert_received(:ran)
      refute_received :ran
    end

    test "reports positive reductions, allocated words and peak heap" do
      metrics = DecodePerf.measure(fn -> Enum.to_list(1..50_000) end)

      assert %{reductions: reductions, allocated_words: allocated, peak_heap_words: peak} = metrics
      assert reductions > 10_000
      assert allocated >= 100_000
      assert peak > 0
    end

    test "grows with the work the function does" do
      small = DecodePerf.measure(fn -> Enum.map(1..20_000, &{&1, &1}) end)
      large = DecodePerf.measure(fn -> Enum.map(1..80_000, &{&1, &1}) end)

      assert large.reductions > small.reductions * 2
      assert large.allocated_words > small.allocated_words * 2
      assert large.peak_heap_words > small.peak_heap_words
    end

    test "counts allocation of a function too small to trigger a garbage collection" do
      tiny = DecodePerf.measure(fn -> Enum.to_list(1..10) end)

      assert tiny.allocated_words >= 20
    end

    test "counts garbage that nothing retains, 4 words per 3-tuple" do
      garbage = DecodePerf.measure(fn -> Enum.each(1..100_000, &{&1, &1, &1}) end)

      assert garbage.allocated_words >= 300_000
    end
  end

  describe "verdict/3" do
    test "passes metrics equal to the baseline" do
      assert DecodePerf.verdict(baseline(), actual(%{}), @versions) == :ok
    end

    test "passes an allocation increase up to 10% and a peak heap increase up to 15%" do
      within = actual(%{allocated_words: 2_200_000, peak_heap_words: 115_000})

      assert DecodePerf.verdict(baseline(), within, @versions) == :ok
    end

    test "ignores a difference of up to 4_000 words, an increase or an improvement" do
      small = baseline(%{allocated_words: 10_000, peak_heap_words: 6_000})

      assert DecodePerf.verdict(small, actual(%{allocated_words: 14_000, peak_heap_words: 10_000}), @versions) == :ok
      assert DecodePerf.verdict(small, actual(%{allocated_words: 6_000, peak_heap_words: 2_000}), @versions) == :ok

      assert {:error, message} = DecodePerf.verdict(small, actual(%{peak_heap_words: 10_001}), @versions)
      assert message =~ "peak_heap_words"
      assert {:error, message} = DecodePerf.verdict(small, actual(%{allocated_words: 5_999}), @versions)
      assert message =~ "stale baseline"
    end

    test "does not gate reductions" do
      assert DecodePerf.verdict(baseline(), actual(%{reductions: 9_000_000}), @versions) == :ok
      assert DecodePerf.verdict(baseline(), actual(%{reductions: 10}), @versions) == :ok
    end

    test "fails an allocation increase over 10%, naming fixture, metric, baseline, actual and delta" do
      assert {:error, message} = DecodePerf.verdict(baseline(), actual(%{allocated_words: 2_220_000}), @versions)

      assert message =~ "a.fit"
      assert message =~ "allocated_words"
      assert message =~ "2_000_000"
      assert message =~ "2_220_000"
      assert message =~ "+11.0%"
      refute message =~ "peak_heap_words"
    end

    test "fails a peak heap increase over 15%" do
      assert {:error, message} = DecodePerf.verdict(baseline(), actual(%{peak_heap_words: 116_000}), @versions)

      assert message =~ "peak_heap_words"
      assert message =~ "+16.0%"
    end

    test "fails an improvement over 20% as a stale baseline" do
      assert {:error, message} = DecodePerf.verdict(baseline(), actual(%{allocated_words: 1_580_000}), @versions)

      assert message =~ "allocated_words"
      assert message =~ "-21.0%"
      assert message =~ "EXT_FIT_REGEN_PERF_BASELINE=1"
    end

    test "passes an improvement of exactly 20%" do
      assert DecodePerf.verdict(baseline(), actual(%{allocated_words: 1_600_000}), @versions) == :ok
      assert {:error, _message} = DecodePerf.verdict(baseline(), actual(%{allocated_words: 1_599_999}), @versions)
    end

    test "lists every offending metric of every fixture" do
      baseline = baseline()

      baseline =
        put_in(baseline.fixtures["b.fit"], %{reductions: 10, allocated_words: 100_000, peak_heap_words: 100_000})

      actual =
        Map.put(actual(%{allocated_words: 4_000_000}), "b.fit", %{
          reductions: 10,
          allocated_words: 200_000,
          peak_heap_words: 300_000
        })

      assert {:error, message} = DecodePerf.verdict(baseline, actual, @versions)

      assert message =~ "a.fit"
      assert message =~ "b.fit"
      assert length(String.split(message, "\n  ")) == 4
    end

    test "fails a fixture that is not in the baseline or only in the baseline" do
      assert {:error, message} = DecodePerf.verdict(baseline(), %{"new.fit" => %{}}, @versions)

      assert message =~ "new.fit"
      assert message =~ "a.fit"
      assert message =~ "EXT_FIT_REGEN_PERF_BASELINE=1"
    end

    test "skips the comparison when the OTP release differs" do
      assert {:skip, message} =
               DecodePerf.verdict(baseline(), actual(%{reductions: 9_000_000}), %{otp: "29", elixir: "1.20"})

      assert message =~ "OTP 28"
      assert message =~ "OTP 29"
      assert message =~ "OTP release and Elixir major.minor recorded in the baseline"
    end

    test "skips the comparison when the Elixir version differs" do
      assert {:skip, message} =
               DecodePerf.verdict(baseline(), actual(%{reductions: 9_000_000}), %{otp: "28", elixir: "1.21"})

      assert message =~ "Elixir 1.20"
      assert message =~ "Elixir 1.21"
    end
  end

  describe "reductions_report/2" do
    test "gives the baseline, actual and difference of each fixture's reductions" do
      report = DecodePerf.reductions_report(baseline(), actual(%{reductions: 1_250_000}))

      assert report =~ "a.fit reductions (not gated)"
      assert report =~ "baseline 1_000_000, actual 1_250_000, 25.0%"
    end

    test "marks a fixture that is not in the baseline, while verdict/3 names the regeneration command" do
      metrics = %{reductions: 1_000_000, allocated_words: 2_000_000, peak_heap_words: 100_000}
      actual = Map.put(actual(%{}), "new.fit", metrics)

      report = DecodePerf.reductions_report(baseline(), actual)

      assert report =~ "new.fit reductions (not gated): not in the baseline, actual 1_000_000"
      assert report =~ "a.fit reductions (not gated): baseline 1_000_000, actual 1_000_000, 0.0%"
      assert {:error, message} = DecodePerf.verdict(baseline(), actual, @versions)
      assert message =~ "new.fit is not in the baseline"
      assert message =~ "EXT_FIT_REGEN_PERF_BASELINE=1"
    end
  end

  describe "baseline_source/2" do
    test "evaluates back to the baseline and groups digits like the formatter" do
      baseline = baseline(%{reductions: 48_167_170, peak_heap_words: 999})
      source = DecodePerf.baseline_source(baseline.versions, baseline.fixtures)

      assert {^baseline, _binding} = Code.eval_string(source)
      assert source =~ "reductions: 48_167_170"
      assert source =~ "peak_heap_words: 999}"
    end

    test "reproduces the checked-in baseline byte for byte, header included" do
      {baseline, _binding} = Code.eval_file(DecodePerf.baseline_path())

      assert DecodePerf.baseline_source(baseline.versions, baseline.fixtures) ==
               File.read!(DecodePerf.baseline_path())
    end
  end

  describe "the fixtures" do
    test "decode within the checked-in baseline" do
      actual = DecodePerf.measure_fixtures()

      if System.get_env("EXT_FIT_REGEN_PERF_BASELINE") do
        File.write!(DecodePerf.baseline_path(), DecodePerf.baseline_source(DecodePerf.current_versions(), actual))
        flunk("baseline regenerated, review the diff of #{Path.relative_to_cwd(DecodePerf.baseline_path())}")
      end

      {baseline, _binding} = Code.eval_file(DecodePerf.baseline_path())

      IO.puts("\n" <> DecodePerf.reductions_report(baseline, actual))

      case DecodePerf.verdict(baseline, actual, DecodePerf.current_versions()) do
        :ok -> :ok
        {:skip, message} -> IO.puts("\n#{message}")
        {:error, message} -> flunk(message)
      end
    end
  end
end
