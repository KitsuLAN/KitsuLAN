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
            commit: commit,
            commit_time: System.get_env("KITSULAN_COMMIT_TIME", "unknown"),
            dirty: System.get_env("KITSULAN_DIRTY") == "true"
          }
      end
    end

    defp from_git do
      with {commit, 0} <- git(["rev-parse", "--short=12", "HEAD"]),
           {commit_time, 0} <- git(["show", "-s", "--format=%cI", "HEAD"]),
           {status, 0} <- git(["status", "--porcelain"]) do
        %{commit: String.trim(commit), commit_time: String.trim(commit_time), dirty: status != ""}
      else
        _ -> %{commit: "unknown", commit_time: "unknown", dirty: false}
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
          commit: String.t(),
          commit_time: String.t(),
          dirty: boolean(),
          built_at: String.t()
        }
  def info, do: Map.merge(%{version: @version, built_at: @built_at}, @git)
end
