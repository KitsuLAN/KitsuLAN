defmodule Kitsulan.SharedThemes do
  @moduledoc "Публичные снимки CSS (Р396). Код не зависит от содержимого и не раскрывает автора."
  import Ecto.Query
  alias Kitsulan.{Error, Repo}
  alias Kitsulan.Identity.User

  @max_bytes 8 * 1024 * 1024
  @max_links 100
  @metadata [:code, :size_bytes, :created_at_ms]
  def max_bytes, do: @max_bytes

  defp owned(uid), do: from(t in "shared_themes", where: t.user_id == ^uid)

  def list(uid),
    do:
      Repo.all(from t in owned(uid), order_by: [desc: t.created_at_ms], select: map(t, @metadata))

  def publish(uid, css) do
    if byte_size(css) > @max_bytes or not String.valid?(css) or String.contains?(css, <<0>>) or
         String.trim(css) == "" do
      {:error, Error.invalid("css", "Expected non-empty UTF-8 CSS up to 8 MiB")}
    else
      digest = :crypto.hash(:sha256, css)

      Repo.transaction(fn ->
        # Один автор может открыть окно отправки одновременно на разных устройствах.
        user =
          Repo.one(
            from u in User,
              where: u.id == ^uid and is_nil(u.deleted_at),
              lock: "FOR UPDATE",
              select: u.id
          )

        if is_nil(user), do: Repo.rollback(Error.new(:not_found, "User not found"))

        existing =
          Repo.one(from t in owned(uid), where: t.digest == ^digest, select: map(t, @metadata))

        existing || insert(uid, digest, css)
      end)
    end
  end

  defp insert(uid, digest, css) do
    if Repo.aggregate(owned(uid), :count) >= @max_links do
      Repo.rollback(
        Error.new(:limit_exceeded, "Too many shared themes", reason: :shared_theme_limit)
      )
    end

    meta = %{
      code: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower),
      size_bytes: byte_size(css),
      created_at_ms: System.system_time(:millisecond)
    }

    Repo.insert_all("shared_themes", [Map.merge(meta, %{user_id: uid, digest: digest, css: css})])
    meta
  end

  def revoke(uid, code) do
    if valid?(code), do: Repo.delete_all(from t in owned(uid), where: t.code == ^code)
    :ok
  end

  def fetch(code, method) do
    if valid?(code) do
      query = from t in "shared_themes", where: t.code == ^code

      case method do
        "HEAD" -> if Repo.exists?(query), do: ""
        "GET" -> Repo.one(from t in query, select: t.css)
      end
    end
  end

  defp valid?(code), do: byte_size(code) == 32 and Regex.match?(~r/\A[0-9a-f]{32}\z/, code)
end
