Code.require_file("support.exs", __DIR__)

defmodule ExtFit.Perf.SupportTest do
  use ExUnit.Case, async: true

  alias ExtFit.Perf.Support
  alias ExtFit.Record.FitData
  alias ExtFit.Types.FieldData

  describe "first_difference/2" do
    test "is nil for strictly equal results" do
      assert Support.first_difference({:ok, [1, 2.0]}, {:ok, [1, 2.0]}) == nil
    end

    test "treats 1.0 and 1 as different" do
      assert Support.first_difference({:ok, [1, 2.0]}, {:ok, [1, 2]}) === {1, 2.0, 2}
    end

    # `-0.0 === 0.0` is true before OTP 27
    if String.to_integer(System.otp_release()) < 27 do
      @tag skip: "needs OTP 27+, where -0.0 and 0.0 are different terms"
    end

    test "treats -0.0 and 0.0 as different" do
      assert Support.first_difference({:ok, [-0.0]}, {:ok, [0.0]}) === {0, -0.0, 0.0}
    end

    test "reports a missing record when one side is shorter" do
      assert {2, :missing, :c} = Support.first_difference({:ok, [:a, :b]}, {:ok, [:a, :b, :c]})
    end

    test "compares the records of an error result before its message" do
      old = {:error, "bad", [:a, :b], <<1>>}

      assert {1, :b, :x} = Support.first_difference(old, {:error, "bad", [:a, :x], <<1>>})
    end

    test "reports a differing error message or rest with no record index" do
      old = {:error, "bad", [:a], <<1>>}

      assert {:meta, {:error, "bad", <<1>>}, {:error, "worse", <<1>>}} =
               Support.first_difference(old, {:error, "worse", [:a], <<1>>})
    end

    test "reports ok versus error as a meta difference" do
      assert {:meta, :ok, {:error, "bad", <<>>}} = Support.first_difference({:ok, []}, {:error, "bad", [], <<>>})
    end
  end

  describe "median/1" do
    test "is the middle value for an odd count" do
      assert Support.median([5, 1, 3]) == 3
    end

    test "is the rounded mean of the middle pair for an even count" do
      assert Support.median([4, 1, 3, 2]) == 3
    end
  end

  describe "parse_args/2" do
    test "drops a leading separator and splits positional arguments from switches" do
      argv = ["--", "tmp/x", "--only", "A*", "--runs", "2"]

      assert {[only: "A*", runs: 2], ["tmp/x"]} = Support.parse_args(argv, only: :string, runs: :integer)
    end

    test "fails on an unknown switch" do
      assert_raise ArgumentError, ~r/--nope/, fn -> Support.parse_args(["--nope"], only: :string) end
    end
  end

  describe "fixtures/1" do
    test "lists the .fit files matching the glob" do
      assert ["Activity.fit"] = "Activity*" |> Support.fixtures() |> Enum.map(&Path.basename/1)
    end

    test "matches at any depth, so the invalid fixtures are part of the default glob" do
      paths = Support.fixtures("*")

      assert Enum.any?(paths, &String.ends_with?(&1, "/files/Activity.fit"))
      assert Enum.any?(paths, &String.ends_with?(&1, "/files/invalid/activity-filecrc.fit"))
    end

    test "selects the invalid fixtures with a directory glob" do
      names = "invalid/*" |> Support.fixtures() |> Enum.map(&Support.name/1)

      assert names != []
      assert Enum.all?(names, &String.starts_with?(&1, "invalid__"))
    end

    test "raises when nothing matches" do
      assert_raise ArgumentError, ~r/no fixtures/, fn -> Support.fixtures("nothing-like-this*") end
    end
  end

  describe "name/1" do
    test "is the file name without extension for a top-level fixture" do
      assert "Activity" = "Activity*" |> Support.fixtures() |> hd() |> Support.name()
    end

    test "includes the directory for a nested fixture" do
      assert "invalid__activity-filecrc" = "invalid/activity-filecrc*" |> Support.fixtures() |> hd() |> Support.name()
    end

    test "is unique across all fixtures" do
      names = "*" |> Support.fixtures() |> Enum.map(&Support.name/1)

      assert names == Enum.uniq(names)
    end
  end

  describe "decode/2" do
    test "returns the decode result" do
      binary = "Activity*" |> Support.fixtures() |> hd() |> File.read!()

      assert {:ok, [_ | _]} = Support.decode(binary, [])
    end

    test "returns a plain term for a decode that raises" do
      binary = "invalid/activity-unexpected-eof*" |> Support.fixtures() |> hd() |> File.read!()

      assert {:raised, MatchError, message} = Support.decode(binary, [])
      assert is_binary(message)
      assert Support.decode(binary, []) === Support.decode(binary, [])
    end
  end

  describe "first_difference/2 with a raised decode" do
    test "is nil when both sides raised the same way" do
      assert Support.first_difference({:raised, MatchError, "x"}, {:raised, MatchError, "x"}) == nil
    end

    test "reports a raise against a result as a meta difference" do
      raised = {:raised, MatchError, "x"}

      assert {:meta, ^raised, {:ok, [:a]}} = Support.first_difference(raised, {:ok, [:a]})
      assert {:meta, {:ok, [:a]}, ^raised} = Support.first_difference({:ok, [:a]}, raised)
    end

    test "reports a different message as a meta difference" do
      assert {:meta, {:raised, MatchError, "x"}, {:raised, MatchError, "y"}} =
               Support.first_difference({:raised, MatchError, "x"}, {:raised, MatchError, "y"})
    end
  end

  describe "first_difference/2 with an unknown shape" do
    test "is a meta difference instead of a crash" do
      assert {:meta, :a, :b} = Support.first_difference(:a, :b)
    end
  end

  describe "changes/2" do
    test "keeps only the keys that differ, including keys hidden from inspect" do
      old = %FitData{local_mesg_num: 1, fields: [], __chunk__: %ExtFit.Chunk{index: 1}}
      new = %FitData{local_mesg_num: 2, fields: [], __chunk__: %ExtFit.Chunk{index: 2}}

      assert {%{local_mesg_num: 1, __chunk__: %{index: 1}}, %{local_mesg_num: 2, __chunk__: %{index: 2}}} =
               Support.changes(old, new)
    end

    test "reports a differing nested definition" do
      assert {%{def_mesg: :a}, %{def_mesg: :b}} = Support.changes(%FitData{def_mesg: :a}, %FitData{def_mesg: :b})
    end

    test "returns the terms themselves when they are not both maps" do
      assert {:missing, %FitData{}} = Support.changes(:missing, %FitData{})
    end
  end

  describe "positive!/2" do
    test "returns a positive integer" do
      assert Support.positive!(1, "--runs") == 1
    end

    test "raises naming the switch for zero or a negative number" do
      assert_raise ArgumentError, ~r/--runs must be at least 1, got 0/, fn -> Support.positive!(0, "--runs") end
      assert_raise ArgumentError, ~r/--runs/, fn -> Support.positive!(-3, "--runs") end
    end
  end

  describe "no_positional!/2" do
    test "accepts no positional arguments" do
      assert Support.no_positional!([], "usage: x") == :ok
    end

    test "raises with the arguments and the usage" do
      assert_raise ArgumentError, ~r/unexpected arguments: stray more\nusage: x/, fn ->
        Support.no_positional!(["stray", "more"], "usage: x")
      end
    end
  end

  describe "save_term!/2" do
    @tag :tmp_dir
    test "creates the parent directory and writes a readable term", %{tmp_dir: dir} do
      file = Path.join([dir, "nested", "deeper", "out.etf"])

      assert Support.save_term!(file, %{a: 1.0}) == :ok
      assert file |> File.read!() |> :erlang.binary_to_term() === %{a: 1.0}
    end
  end

  describe "first_difference/2 with a shorter new side" do
    test "reports the missing new record" do
      assert {1, :b, :missing} = Support.first_difference({:ok, [:a, :b]}, {:ok, [:a]})
    end
  end

  describe "option_sets/0" do
    test "decode Activity.fit to pairwise different output" do
      binary = "Activity.fit" |> Support.fixtures() |> hd() |> File.read!()
      results = for {set, opts} <- Support.option_sets(), do: {set, Support.decode(binary, opts)}

      for {{set, result}, index} <- Enum.with_index(results),
          {other_set, other_result} <- Enum.drop(results, index + 1) do
        refute result === other_result, "#{set} and #{other_set} decode identically"
      end
    end
  end

  describe "check_snapshot/3 and verdict/1" do
    setup do
      fixture = "Activity.fit" |> Support.fixtures() |> hd()
      [fixture: fixture, binary: File.read!(fixture)]
    end

    defp write_snapshot!(file, term), do: File.write!(file, :erlang.term_to_binary(term, [:compressed]))

    @tag :tmp_dir
    test "is :ok for a snapshot of the same decode", %{tmp_dir: dir, fixture: fixture, binary: binary} do
      snapshot = Path.join(dir, "default.etf")
      write_snapshot!(snapshot, Support.decode(binary, []))

      assert Support.check_snapshot(snapshot, fixture, []) == :ok
      assert Support.verdict([:ok, Support.check_snapshot(snapshot, fixture, [])]) == {2, 0}
    end

    @tag :tmp_dir
    test "decodes with the given options, for every option set", %{tmp_dir: dir, fixture: fixture, binary: binary} do
      for {set, opts} <- Support.option_sets() do
        snapshot = Path.join(dir, "#{set}.etf")
        write_snapshot!(snapshot, Support.decode(binary, opts))

        assert Support.check_snapshot(snapshot, fixture, opts) == :ok, "#{set} does not round trip"
      end
    end

    @tag :tmp_dir
    test "is :missing, counted as failed, without a snapshot file", %{tmp_dir: dir, fixture: fixture} do
      missing = Support.check_snapshot(Path.join(dir, "absent.etf"), fixture, [])

      assert missing == :missing
      assert Support.verdict([:ok, missing]) == {1, 1}
    end

    @tag :tmp_dir
    test "is a counted mismatch for another option set's snapshot", %{tmp_dir: dir, fixture: fixture, binary: binary} do
      snapshot = Path.join(dir, "default.etf")
      write_snapshot!(snapshot, Support.decode(binary, expand_components: false))

      mismatch = Support.check_snapshot(snapshot, fixture, [])

      assert {:mismatch, {index, _old, _new}} = mismatch
      assert is_integer(index)
      assert Support.verdict([:ok, mismatch]) == {1, 1}
    end
  end

  describe "field_difference/2" do
    defp record(fields), do: %FitData{def_mesg: %{big: :definition}, fields: fields}

    test "is nil for records that are not both FitData" do
      assert Support.field_difference(:a, :b) == nil
      assert Support.field_difference(record([]), :b) == nil
    end

    test "is nil when the fields are equal" do
      assert Support.field_difference(record([%FieldData{value: 1}]), record([%FieldData{value: 1}])) == nil
    end

    test "reports the first differing field index with only the differing keys" do
      same = %FieldData{value: 5, field: %{name: :cadence}}
      old = record([same, %FieldData{value: 1.0, raw_value: 10, field: %{name: :speed}}])
      new = record([same, %FieldData{value: 1, raw_value: 10, field: %{name: :speed}}])

      assert {1, :speed, %{value: 1.0}, %{value: 1}} === Support.field_difference(old, new)
    end

    test "has a nil name for a field without a definition" do
      assert {0, nil, %{value: 1}, %{value: 2}} =
               Support.field_difference(record([%FieldData{value: 1}]), record([%FieldData{value: 2}]))
    end

    test "reports a missing field when one side has fewer fields" do
      field = %FieldData{value: 1, field: %{name: :speed}}

      assert {1, :speed, :missing, ^field} = Support.field_difference(record([field]), record([field, field]))
      assert {1, :speed, ^field, :missing} = Support.field_difference(record([field, field]), record([field]))
    end
  end
end
