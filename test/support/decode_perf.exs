defmodule ExtFit.DecodePerf do
  @moduledoc false
  # Measures what decoding a fixture costs and compares it with test/support/decode_perf_baseline.exs.
  # The gate itself is test/ext_fit/decode_perf_test.exs.
  #
  # Wall time is not gated: it varies by about 10% between runs on one machine. Allocated words depend
  # on the code and the OTP/Elixir version, and moved by up to about 4% between VM invocations; the
  # warmup in `measure/1` removes the extra cost of a cold first run.

  alias ExtFit.ManifestSource

  @baseline_path __DIR__ |> Path.join("decode_perf_baseline.exs") |> Path.expand()
  @metrics [:reductions, :allocated_words, :peak_heap_words]

  # One fixture per shape: the largest file, big-endian, developer data, compressed timestamp
  # headers and a small file.
  @fixtures [
    "activity-large-fenxi2-multisport.fit",
    "avg-speed.fit",
    "2023-06-04-garmin-955-running.fit",
    "compressed-speed-distance.fit",
    "Activity.fit"
  ]

  # Reductions are recorded and reported but not gated: the garbage collector's work is charged as
  # reductions, and in a test run that has run other tests first they moved by up to 9% between VM
  # invocations. Allocated words stand in for CPU.
  #
  # Allowed increase over the baseline, in percent of the gated metrics. Allocation moves by up to
  # about 4% between invocations, hence 10%. The peak heap is read at garbage collection events: a heap that
  # grows at a slightly different moment moves it by a block size step, hence 15%.
  @tolerance_percent %{allocated_words: 10, peak_heap_words: 15}

  # A difference of at most this many words is never a failure: the peak heap of the smallest fixture
  # (about 6 000 words) was 37% higher in one test run out of four, a block size step and not a change
  # in the code.
  @slack_words 4_000

  # An improvement larger than this fails too: a baseline that is a fifth too high lets a later
  # regression of the same size pass unnoticed.
  @stale_percent 20

  @regen_hint "regenerate with EXT_FIT_REGEN_PERF_BASELINE=1 mix test test/ext_fit/decode_perf_test.exs and review the diff"

  def baseline_path, do: @baseline_path

  @doc "OTP release and Elixir `major.minor`: the baseline only applies to the versions it was recorded on."
  def current_versions do
    %Version{major: major, minor: minor} = Version.parse!(System.version())
    %{otp: List.to_string(:erlang.system_info(:otp_release)), elixir: "#{major}.#{minor}"}
  end

  @doc "`%{fixture => metrics}` of decoding each of the fixtures with the default options."
  def measure_fixtures do
    Map.new(@fixtures, fn name ->
      input = ExtFit.Fixtures.dir() |> Path.join(name) |> File.read!()
      {name, measure(fn -> {:ok, _records} = ExtFit.Decode.decode(input) end)}
    end)
  end

  @doc """
  Runs `fun` four times in fresh processes: a warmup (code loading, caches, heap growth) and a run
  with garbage collection tracing on that measures the heap, then a warmup and a run that measures
  reductions. Returns `%{reductions:, allocated_words:, peak_heap_words:}`. The reductions are taken
  without tracing, which made them vary by over 10% between a VM that had run other measurements and
  a fresh one.

    * `:reductions` is the difference of `process_info(:reductions)`.
    * `:allocated_words` is what the garbage collector reclaimed during the run plus the growth of the
      live heap, between a major collection before the run and one after it (so a run too small to
      trigger a collection still measures). The words come from the `wordsize` of the `gc_minor_end`
      and `gc_major_end` trace events, which is the number of words reclaimed by that collection
      (documented for `gc_minor_end` in the OTP 28 docs of `trace:process/4`: "size of reclaimed
      memory = start `heap_size` - end `heap_size`"; for `gc_major_end` the garbage-only test in
      decode_perf_test.exs pins it). Off-heap binaries are not counted.
    * `:peak_heap_words` is the largest `heap_size + old_heap_size` (words in use, not the allocated
      blocks, which grow in steps of 40% or more and made the number jump between runs) left after
      any collection of the run.
  """
  def measure(fun) do
    heap = measure_heap(fun)
    Map.put(heap, :reductions, measure_reductions(fun))
  end

  defp measure_reductions(fun) do
    parent = self()

    {pid, monitor} =
      spawn_monitor(fn ->
        fun.()
        {:reductions, before} = Process.info(self(), :reductions)
        fun.()
        {:reductions, finish} = Process.info(self(), :reductions)
        send(parent, {self(), :reductions, finish - before})
      end)

    {:reductions, reductions} = await(pid, monitor, :reductions)
    Process.demonitor(monitor, [:flush])
    reductions
  end

  defp measure_heap(fun) do
    parent = self()
    {pid, monitor} = spawn_monitor(fn -> measured_process(parent, fun) end)

    await(pid, monitor, :warm)
    :erlang.trace(pid, true, [:garbage_collection])
    send(pid, :go)
    await(pid, monitor, :done)
    :erlang.trace(pid, false, [:garbage_collection])
    delivered = :erlang.trace_delivered(pid)

    receive do
      {:trace_delivered, ^pid, ^delivered} -> :ok
    end

    send(pid, :stop)
    Process.demonitor(monitor, [:flush])

    heap_metrics(trace_events(pid))
  end

  defp measured_process(parent, fun) do
    fun.()
    send(parent, {self(), :warm})

    receive do
      :go -> :ok
    end

    :erlang.garbage_collect()
    fun.()
    :erlang.garbage_collect()
    send(parent, {self(), :done})

    receive do
      :stop -> :ok
    end
  end

  defp await(pid, monitor, tag) do
    receive do
      {^pid, ^tag} -> tag
      {^pid, ^tag, value} -> {tag, value}
      {:DOWN, ^monitor, :process, ^pid, reason} -> exit({:measured_function_failed, reason})
    end
  end

  defp trace_events(pid) do
    receive do
      {:trace, ^pid, tag, info} when tag in [:gc_minor_start, :gc_minor_end, :gc_major_start, :gc_major_end] ->
        [{tag, info} | trace_events(pid)]
    after
      0 -> []
    end
  end

  # events: `:erlang.garbage_collect/0` before the run (a minor and a major collection), then the
  # collections of the run, ending with the same two after it.
  defp heap_metrics(events) do
    {_collected_before, [{:gc_major_end, before} | run]} = Enum.split_while(events, &(elem(&1, 0) != :gc_major_end))
    run_metrics(before, run)
  end

  defp run_metrics(before, run) do
    ends = for {tag, info} <- run, tag in [:gc_minor_end, :gc_major_end], do: info
    reclaimed = ends |> Enum.map(& &1[:wordsize]) |> Enum.sum()

    %{
      allocated_words: reclaimed + live_words(List.last(ends)) - live_words(before),
      peak_heap_words: ends |> Enum.map(&live_words/1) |> Enum.max()
    }
  end

  defp live_words(info), do: info[:heap_size] + info[:old_heap_size]

  @doc """
  Compares `actual` (`%{fixture => metrics}`) with the `baseline` (`%{versions:, fixtures:}`) recorded
  for `current_versions`: `:ok`, `{:skip, message}` when the baseline was recorded on other versions, or
  `{:error, message}` listing every metric that grew past its tolerance or shrank past the stale limit.
  """
  def verdict(%{versions: recorded}, _actual, current_versions) when recorded != current_versions do
    {:skip,
     "decode perf baseline not compared: it applies to the OTP release and Elixir major.minor recorded in the " <>
       "baseline (#{describe(recorded)}), running #{describe(current_versions)}"}
  end

  def verdict(%{fixtures: baseline}, actual, _current_versions) do
    case problems(baseline, actual) do
      [] -> :ok
      problems -> {:error, "decode perf differs from the baseline, #{@regen_hint}:\n  #{Enum.join(problems, "\n  ")}"}
    end
  end

  @doc "One line per fixture with its reductions against the baseline's (reported, not gated)."
  def reductions_report(%{fixtures: baseline}, actual) do
    Enum.map_join(Enum.sort(actual), "\n", fn {name, %{reductions: reductions}} ->
      "#{name} reductions (not gated): " <> reductions_comparison(baseline[name], reductions)
    end)
  end

  defp reductions_comparison(nil, reductions), do: "not in the baseline, actual #{ManifestSource.integer(reductions)}"

  defp reductions_comparison(%{reductions: expected}, reductions) do
    percent = :erlang.float_to_binary((reductions - expected) * 100 / expected, decimals: 1)

    "baseline #{ManifestSource.integer(expected)}, actual #{ManifestSource.integer(reductions)}, #{percent}%"
  end

  defp describe(%{otp: otp, elixir: elixir}), do: "OTP #{otp}, Elixir #{elixir}"

  defp problems(baseline, actual) do
    unlisted = for name <- Enum.sort(Map.keys(actual) -- Map.keys(baseline)), do: "#{name} is not in the baseline"
    missing = for name <- Enum.sort(Map.keys(baseline) -- Map.keys(actual)), do: "#{name} is only in the baseline"

    drifted =
      for {name, metrics} <- Enum.sort(actual),
          expected = baseline[name],
          metric <- Map.keys(@tolerance_percent),
          problem = metric_problem(name, metric, expected[metric], metrics[metric]),
          do: problem

    unlisted ++ missing ++ drifted
  end

  defp metric_problem(name, metric, baseline, actual) do
    percent = (actual - baseline) * 100 / baseline

    cond do
      actual - baseline > @slack_words and (actual - baseline) * 100 > baseline * @tolerance_percent[metric] ->
        line(name, metric, baseline, actual, percent, "over")

      baseline - actual > @slack_words and (baseline - actual) * 100 > baseline * @stale_percent ->
        line(name, metric, baseline, actual, percent, "stale")

      true ->
        nil
    end
  end

  defp line(name, metric, baseline, actual, percent, kind) do
    sign = if percent >= 0, do: "+", else: ""
    delta = "#{sign}#{:erlang.float_to_binary(percent, decimals: 1)}%"

    note =
      if kind == "over",
        do: "more than #{@tolerance_percent[metric]}% over",
        else: "more than #{@stale_percent}% under (stale baseline)"

    "#{name} #{metric}: baseline #{ManifestSource.integer(baseline)}, actual #{ManifestSource.integer(actual)}, #{delta}, #{note}"
  end

  @doc "The source of test/support/decode_perf_baseline.exs for `versions` and `fixtures` (`%{fixture => metrics}`)."
  def baseline_source(versions, fixtures) do
    entries =
      fixtures
      |> Enum.sort()
      |> Enum.map_join(", ", fn {name, metrics} ->
        values = Enum.map_join(@metrics, ", ", &"#{&1}: #{ManifestSource.integer(metrics[&1])}")
        "#{inspect(name)} => %{#{values}}"
      end)

    source =
      "%{versions: %{otp: #{inspect(versions.otp)}, elixir: #{inspect(versions.elixir)}}, fixtures: %{#{entries}}}"

    header() <> (source |> Code.format_string!(line_length: 118) |> IO.iodata_to_binary()) <> "\n"
  end

  defp header do
    """
    # What decoding a few fixtures costs, pinned by test/ext_fit/decode_perf_test.exs: `:reductions`
    # (CPU), `:allocated_words` and `:peak_heap_words` (memory), measured as
    # ExtFit.DecodePerf.measure/1 documents, on the OTP release and Elixir version below.
    #
    # `mix test` fails when a metric is more than #{@tolerance_percent.allocated_words}% (allocation) or #{@tolerance_percent.peak_heap_words}% (peak heap) above these
    # numbers (and by more than #{ManifestSource.integer(@slack_words)} words), or more than #{@stale_percent}% below them. Reductions
    # are recorded and printed but not gated: they moved by up to 9% between runs. The comparison is
    # skipped on other versions.
    # Regenerate on purpose, after a change that is meant to move them, with
    #
    #     EXT_FIT_REGEN_PERF_BASELINE=1 mix test test/ext_fit/decode_perf_test.exs
    #
    # and review the diff of this file.
    """
  end
end
