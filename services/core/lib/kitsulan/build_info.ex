defmodule Kitsulan.BuildInfo do
  @moduledoc """
  Какая это сборка: версия, коммит, время коммита, были ли незакоммиченные
  правки и когда собрано. Видно в `GET /health`.

  Значения фиксируются при компиляции. В Docker их передаёт
  `deploy/build.sh` (переменные `KITSULAN_COMMIT`, `KITSULAN_COMMIT_TIME`,
  `KITSULAN_DIRTY`); без них модуль сам спрашивает git, а без git пишет
  `unknown`. При разработке модуль пересобирается, когда меняется коммит
  или набор незакоммиченных правок.
  """

  @version Mix.Project.config()[:version]

  defmodule Git do
    @moduledoc false

    @doc "Коммит, время коммита и признак незакоммиченных правок из окружения или git."
    def describe do
      case System.get_env("KITSULAN_COMMIT") do
        nil ->
          from_git()

        commit ->
          %{
            build_number: System.get_env("KITSULAN_BUILD_NUMBER") |> blank_to_nil(),
            commit: commit,
            commit_time: System.get_env("KITSULAN_COMMIT_TIME", "unknown"),
            dirty: System.get_env("KITSULAN_DIRTY") == "true"
          }
      end
    end

    def format_number(nil), do: "????"
    def format_number(value), do: String.pad_leading(value, 4, "0")

    defp blank_to_nil(""), do: nil
    defp blank_to_nil(value), do: value

    defp from_git do
      with {commit, 0} <- git(["rev-parse", "--short=12", "HEAD"]),
           {commit_time, 0} <- git(["show", "-s", "--format=%cI", "HEAD"]),
           {status, 0} <- git(["status", "--porcelain"]) do
        number =
          case {git(["rev-parse", "--is-shallow-repository"]),
                git(["rev-list", "--count", "HEAD"])} do
            {{"false\n", 0}, {count, 0}} -> String.trim(count)
            _ -> nil
          end

        %{
          build_number: number,
          commit: String.trim(commit),
          commit_time: String.trim(commit_time),
          dirty: status != ""
        }
      else
        _ -> %{build_number: nil, commit: "unknown", commit_time: "unknown", dirty: false}
      end
    end

    defp git(args) do
      System.cmd("git", args, stderr_to_stdout: true)
    rescue
      ErlangError -> {"", 1}
    end
  end

  @git Git.describe()
  @built_at DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  @doc false
  # Пересобрать модуль, если коммит или незакоммиченные правки изменились.
  def __mix_recompile__?, do: Git.describe() != @git

  @spec info() :: %{
          version: String.t(),
          build_number: String.t() | nil,
          display_version: String.t(),
          commit: String.t(),
          commit_time: String.t(),
          dirty: boolean(),
          built_at: String.t()
        }
  def info do
    version = Version.parse!(@version)

    suffix =
      case version.pre do
        [] -> ""
        [stage, n] -> " · #{String.capitalize(stage)} #{n}"
        parts -> " · #{Enum.join(parts, ".")}"
      end

    number = Git.format_number(@git.build_number)

    label =
      "#{version.major}.#{version.minor}.#{version.patch}.#{number}#{suffix} · #{String.slice(@git.commit, 0, 8)}"

    Map.merge(@git, %{version: @version, display_version: label, built_at: @built_at})
  end
end
