defmodule Ainalrami.Sweep1222Test do
  @moduledoc """
  The eight findings of the sweep of 2026-12-22 (A1-A8): the bye C.2 forbids
  in the advice around a pairing, and lines the reader or the writer took
  too literally.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Ainalrami.{Alternatives, CLI, EventFormat, Generator, Pairing, PairingInput, Trf}
  alias Ainalrami.Tiebreaks.Team

  defp g(opponent, colour, result), do: %{opponent_rank: opponent, colour: colour, result: result}
  defp bye, do: g(nil, nil, "U")
  defp p(rank, points, games), do: %{rank: rank, points: points, games: games}

  # One round played by seven; 7 had the bye in it.
  defp seven do
    [
      p(1, 1.0, [g(4, "w", "1")]),
      p(2, 1.0, [g(5, "b", "1")]),
      p(3, 1.0, [g(6, "w", "1")]),
      p(4, 0.0, [g(1, "b", "0")]),
      p(5, 0.0, [g(2, "w", "0")]),
      p(6, 0.0, [g(3, "b", "0")]),
      p(7, 1.0, [bye()])
    ]
  end

  describe "a second bye" do
    test "judge/4 lists it apart from the forbidden pairs" do
      players = seven()
      played = Pairing.pair_next_round(players)
      refute {7, nil} in played

      judged = Alternatives.judge(players, played, [{1, 2}, {3, 4}, {5, 6}, {7, nil}])
      assert judged.bye_violations == [%{players: [7], reason: :bye, bye_reason: :pairing_bye}]
      # OpenPairings takes two players out of every entry here.
      assert judged.violations == []

      assert Alternatives.judge(players, played, played).bye_violations == []
    end

    test "each reason is C.2's own, and a preference is not a rule" do
      players = [
        p(1, 1.0, [g(nil, nil, "F")]),
        p(2, 1.0, [g(3, "w", "+")]),
        p(3, 0.0, [g(2, "b", "-")])
      ]

      reason = fn rank, opts ->
        [{a, b}] = [List.to_tuple([1, 2, 3] -- [rank])]
        Alternatives.bye_violations(players, [{a, b}, {rank, nil}], opts)
      end

      assert [%{bye_reason: :full_point_bye}] = reason.(1, [])
      assert [%{bye_reason: :forfeit_win}] = reason.(2, [])
      assert [] = reason.(3, [])
      assert [%{bye_reason: :organiser_exclusion}] = reason.(3, bye_exclusions: [3])

      assert [] = reason.(3, bye_exclusions: [3], bye_preference_exclusions: [3])
    end

    test "no_show/4 offers no fix that gives one, over 60 events with byes and forfeits" do
      counts =
        1..60
        |> Task.async_stream(&illegal_fixes/1, timeout: 60_000)
        |> Enum.map(fn {:ok, counts} -> counts end)

      assert counts |> Enum.map(&elem(&1, 0)) |> Enum.sum() > 400
      assert counts |> Enum.map(&elem(&1, 1)) |> Enum.sum() > 1_000
      assert counts |> Enum.map(&elem(&1, 2)) |> Enum.sum() == 0
    end

    # {no-shows asked, fixes offered, fixes that give a forbidden bye}
    defp illegal_fixes(seed) do
      {text, _} =
        Generator.generate(
          seed: seed,
          players: 11 + rem(seed, 12),
          rounds: 6,
          requested_bye_pct: 6,
          forfeit_pct: 4
        )

      players = text |> Trf.parse() |> Map.fetch!(:players) |> EventFormat.before_round(6)
      players = Enum.map(players, &%{&1 | games: Enum.take(&1.games, 5)})
      pairs = Pairing.pair_next_round(players)
      barred = for {rank, reason} <- Pairing.bye_eligibility(players), reason, do: rank

      for {white, black} <- pairs, black != nil, reduce: {0, 0, 0} do
        {asked, offered, illegal} ->
          options = Alternatives.no_show(players, pairs, white).options
          bad = for %{pairs: fix} <- options, {holder, nil} <- fix, holder in barred, do: holder
          {asked + 1, offered + length(options), illegal + length(bad)}
      end
    end

    test "a pairing group of one has no legal round when its player had the bye" do
      players = [
        p(1, 1.0, [g(2, "w", "1")]),
        p(2, 0.0, [g(1, "b", "0")]),
        p(3, 1.0, [bye()]),
        p(4, 0.0, [g(5, "w", "0")]),
        p(5, 1.0, [g(4, "b", "1")])
      ]

      # The other four on their own can be paired, and 4 may have the bye.
      assert_raise Pairing.NoValidPairingError, fn ->
        EventFormat.pair_next_round(players, groups: [[1, 2, 4, 5], [3]])
      end

      assert {4, nil} in EventFormat.pair_next_round(players, groups: [[1, 5, 2, 3], [4]])

      assert_raise Pairing.NoValidPairingError, ~r/organiser exclusion/, fn ->
        EventFormat.pair_next_round(players, groups: [[1, 5, 2, 3], [4]], bye_exclusions: [4])
      end
    end

    @tag :tmp_dir
    test "-x --judge says so", %{tmp_dir: dir} do
      players = Enum.map(seven(), &Map.put(&1, :name, "P#{&1.rank}"))
      path = Path.join(dir, "seven.trf")

      File.write!(
        path,
        Trf.serialize(%{tournament: %{name: "X", number_of_rounds: 5}, players: players})
      )

      out =
        capture_io(fn ->
          capture_io(:stderr, fn -> CLI.run([path, "-x", "-q", "--judge=1-2,3-4,5-6,7-0"]) end)
        end)

      assert out =~ "illegal: the bye for 7 - they already had one"
    end
  end

  describe "ranges in a file" do
    defp file(lines) do
      player = fn rank ->
        "001 " <>
          String.pad_leading("#{rank}", 4) <>
          "      " <>
          String.pad_trailing("P#{rank}", 33) <>
          " 2000 BEL" <> String.duplicate(" ", 28) <> "0.0" <> "    #{rank}"
      end

      Enum.join(["012 X", player.(1), player.(2)] ++ lines, "\r\n") <> "\r\n"
    end

    defp line_250(mp, gp, r1, r2, first, last) do
      "250 " <>
        String.pad_leading(mp, 5) <>
        String.pad_leading(gp, 5) <>
        String.pad_leading("#{r1}", 4) <>
        String.pad_leading("#{r2}", 4) <>
        String.pad_leading("#{first}", 5) <> String.pad_leading("#{last}", 5)
    end

    @teams [
      "310   1 Team1                            1",
      "310   2 Team2                            2"
    ]

    # Read in a process that dies at 200 MB, so a regression is a failure
    # here and not the machine's.
    defp read(lines) do
      me = self()

      {pid, ref} =
        :erlang.spawn_opt(
          fn ->
            answer =
              try do
                {:read, Trf.parse(file(lines))}
              rescue
                e in Trf.ValidationError -> {:refused, Exception.message(e)}
              end

            send(me, {:answer, answer})
          end,
          [:monitor, max_heap_size: %{size: 25_000_000, kill: true, error_logger: false}]
        )

      receive do
        {:answer, answer} -> answer
        {:DOWN, ^ref, _, _, reason} -> {:died, reason}
      after
        10_000 ->
          Process.exit(pid, :kill)
          :timeout
      end
    end

    test "a round past 999 is refused in XXO and in 250" do
      for keyword <- ~w(bye-want bye-want-soft bye-avoid bye-avoid-soft bye-exclude) do
        assert {:refused, message} = read(["XXO #{keyword} 1@1-999999999"])
        assert message =~ "up to round 999"
      end

      assert {:refused, "250: round 9999 is past 999" <> _} =
               read([line_250("", "1.0", 1, 9999, 1, 2)])

      assert {:refused, "250: round 9999 is past 999" <> _} =
               read(@teams ++ [line_250("1.0", "", 1, 9999, 1, 2)])
    end

    test "many ranges together are refused before they are written out" do
      assert {:refused, "XXO bye-want: the ranges" <> _} =
               read([Enum.join(["XXO bye-want" | List.duplicate("1@1-999", 6_000)], " ")])

      assert {:refused, "250: the ranges" <> _} =
               read(@teams ++ [line_250("1.0", "", 1, 999, 1, 99_999)])

      assert {:refused, "250: the ranges" <> _} =
               read(List.duplicate(line_250("", "1.0", 1, 999, 1, 2), 3_000))
    end

    test "a range over numbers that are no player costs and changes nothing" do
      assert {:read, %{players: [one, two]}} = read([line_250("", "1.0", 1, 2, 1, 99_999)])
      assert {one.accelerations, two.accelerations} == {[1.0, 1.0], [1.0, 1.0]}
    end

    test "ranges that overlap: the later line wins for the rounds it names" do
      lines = [
        line_250("", "1.0", 1, 4, 1, 2),
        line_250("", "0.5", 3, 3, 1, 1),
        line_250("", "2.0", 6, 7, 1, 1)
      ]

      assert {:read, %{players: [one, two]}} = read(lines)
      assert one.accelerations == [1.0, 1.0, 0.5, 1.0, 0.0, 2.0, 2.0]
      assert two.accelerations == [1.0, 1.0, 1.0, 1.0]

      team = [line_250("2.0", "", 1, 2, 1, 6), line_250("", "1.0", 2, 4, 5, 7)]
      assert {:read, %{tournament: %{team_accelerations: table}}} = read(@teams ++ team)
      assert table[1] == [{2.0, 0.0}, {2.0, 0.0}]
      assert table[5] == [{2.0, 0.0}, {0.0, 1.0}, {0.0, 1.0}, {0.0, 1.0}]
      assert table[7] == [{0.0, 0.0}, {0.0, 1.0}, {0.0, 1.0}, {0.0, 1.0}]
    end

    test "parse_rounds/1 writes each round once" do
      assert PairingInput.parse_rounds("7+3-4") == {:ok, [3, 4, 7]}
      assert PairingInput.parse_rounds("2-6+4-8+5+1") == {:ok, Enum.to_list(1..8)}
      assert PairingInput.parse_rounds("1-9+3-4+9") == {:ok, Enum.to_list(1..9)}
      assert PairingInput.parse_rounds("999") == {:ok, [999]}

      for text <- ["1000", "1-1000", "4-3", "0", "", "3+", "a", "1-2-3"],
          do: assert(PairingInput.parse_rounds(text) == :error)

      repeated = Enum.join(List.duplicate("1-999", 50_000), "+")
      assert PairingInput.parse_rounds(repeated) == {:ok, Enum.to_list(1..999)}
    end
  end

  describe "headings and dates" do
    defp two, do: for(r <- 1..2, do: %{rank: r, name: "P#{r}", points: 0.0, games: []})

    test "a line break in a heading does not write a second record" do
      for field <- [:name, :city, :federation, :chief_arbiter, :time_control, :generator],
          break <- ["\r\n", "\n", "\r"] do
        tournament = Map.put(%{name: "Open"}, field, "Open#{break}XXP 1 2")
        text = Trf.serialize(%{tournament: tournament, players: two()})
        assert Trf.parse(text).tournament[:forbidden_pairs] in [nil, []]
        assert text =~ ~r/^\d{3} Open +XXP 1 2\r$/m
      end

      deputies = %{name: "Open", deputy_arbiters: ["A\nXXP 1 2"]}
      text = Trf.serialize(%{tournament: deputies, players: two()})
      assert Trf.parse(text).tournament[:forbidden_pairs] in [nil, []]
    end

    test "a round without a date keeps its place" do
      round_trip = fn dates ->
        %{tournament: %{name: "Open", round_dates: dates}, players: two()}
        |> Trf.serialize()
        |> Trf.parse()
        |> then(& &1.tournament[:round_dates])
      end

      assert round_trip.(["2026-12-01", nil, "2026-12-03"]) == ["2026-12-01", nil, "2026-12-03"]
      assert round_trip.([nil, "", "2026-12-03"]) == [nil, nil, "2026-12-03"]
      # What is empty at the end is no round at all, as before.
      assert round_trip.(["2026-12-01", nil, nil]) == ["2026-12-01"]
    end
  end

  test "team tie-breaks: the worked-out parts add up to the value, whichever score comes first" do
    [path | _] = Path.wildcard("test/fixtures/**/teams_base.trf")
    teams = path |> File.read!() |> Trf.parse() |> Team.from_trf()

    for first <- ["MPTS", "GPTS"] do
      {:ok, values} = Team.compute(teams, [first, "BH"])
      {:ok, working} = Team.working(teams, [first, "BH"])
      assert map_size(working["BH"]) > 0

      for {id, parts} <- working["BH"] do
        sum = parts |> Enum.map(&(&1[:value] || &1[:points] || 0)) |> Enum.sum()
        assert_in_delta sum, values["BH"][id], 0.001, "team #{id}, #{first} first"
      end
    end
  end
end
