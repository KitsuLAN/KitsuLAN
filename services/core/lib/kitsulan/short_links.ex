defmodule Kitsulan.ShortLinks do
  @moduledoc """
  Короткие ссылки (Р337, Р340): `https://<инстанс>/s/<код>`.

  Цель — свой адрес инстанса (путь от `/`: сообщение, канал, приглашение) или чужой сайт (`http`/
  `https`), если администратор включил чужие (`external_short_links`, по умолчанию выключено). Свой
  адрес открывается сразу переадресацией; чужой — страницей-предупреждением (`KitsulanWeb.LinkController`).

  - Код — 8 знаков алфавита `Kitsulan.Identity.ShortCode` (~40 бит), регистр не важен; в базе —
    открытым: это адрес, не секрет.
  - Та же живая цель того же человека — та же ссылка. Живых у человека — до 500.
  - Срок: свои адреса — без срока, чужие — 30 дней; просроченные убирает уборка (`Kitsulan.Janitor`).
  - Удаляют автор и администратор инстанса (панель, с записью в журнал); учётная запись уходит —
    уходят и её ссылки (`Kitsulan.Identity.Deletion`). Счётчиков переходов нет.

  Пределы частоты — у команды (`KitsulanWeb.Rpc.LinkService`) и страницы.
  """

  import Ecto.Query

  alias Kitsulan.{Audit, Error, Instance, Repo}
  alias Kitsulan.Identity.{ShortCode, User}
  alias Kitsulan.ShortLinks.ShortLink

  @code_length 8
  @max_target 2048
  @max_per_user 500
  @external_ttl_s 30 * 86_400
  @code_attempts 5

  @typedoc "Цель: свой путь или чужой адрес."
  @type target :: {:path, String.t()} | {:url, String.t()}

  @doc "Длина кода ссылки."
  @spec code_length() :: pos_integer()
  def code_length, do: @code_length

  @doc "Сколько живых ссылок может быть у человека."
  @spec max_per_user() :: pos_integer()
  def max_per_user, do: @max_per_user

  @doc """
  Короткая ссылка человека на цель. Та же живая цель — прежняя ссылка, второе в ответе — `false`.
  Цель не прошла проверку — INVALID_ARGUMENT у поля `path` или `url`; чужие сайты выключены —
  FAILED_PRECONDITION; живых ссылок уже #{@max_per_user} — LIMIT_EXCEEDED.
  """
  @spec create(non_neg_integer(), target()) ::
          {:ok, ShortLink.t(), boolean()} | {:error, Error.t()}
  def create(user_id, target) do
    with {:ok, external, target} <- check_target(target),
         :ok <- external_allowed(external) do
      Repo.transaction(fn ->
        # Строка человека — замок: проверка предела и вставка не разъедутся при одновременных
        # просьбах. `NO KEY UPDATE` не мешает ссылкам на него из других таблиц.
        Repo.one!(from u in User, where: u.id == ^user_id, lock: "FOR NO KEY UPDATE", select: 1)
        now = DateTime.utc_now()

        case Repo.one(live(now) |> where([l], l.author_id == ^user_id and l.target == ^target)) do
          %ShortLink{} = link ->
            {link, false}

          nil ->
            # Просроченная, ещё не убранная, держит уникальность автора и цели.
            Repo.delete_all(
              from l in ShortLink, where: l.author_id == ^user_id and l.target == ^target
            )

            if Repo.aggregate(live(now) |> where([l], l.author_id == ^user_id), :count) >=
                 @max_per_user,
               do: Repo.rollback(limit_error())

            {insert!(user_id, external, target, now, @code_attempts), true}
        end
      end)
      |> case do
        {:ok, {link, created}} -> {:ok, link, created}
        {:error, %Error{} = error} -> {:error, error}
      end
    end
  end

  @doc "Живая ссылка по коду (с разделителями и в любом регистре). Нет, удалена, срок вышел — NOT_FOUND."
  @spec resolve(String.t()) :: {:ok, ShortLink.t()} | {:error, Error.t()}
  def resolve(code) when is_binary(code) do
    with {:ok, code} <- ShortCode.canonical(code, @code_length),
         %ShortLink{} = link <- Repo.one(live(DateTime.utc_now()) |> where([l], l.code == ^code)) do
      {:ok, link}
    else
      _ -> {:error, not_found()}
    end
  end

  @doc "Ссылка с автором — для страницы-предупреждения: имя и отображаемое имя."
  @spec resolve_with_author(String.t()) ::
          {:ok, ShortLink.t(), %{username: String.t(), display_name: String.t()} | nil}
          | {:error, Error.t()}
  def resolve_with_author(code) do
    with {:ok, link} <- resolve(code) do
      author =
        Repo.one(
          from u in User,
            where: u.id == ^link.author_id and is_nil(u.deleted_at),
            select: %{username: u.username, display_name: u.display_name}
        )

      {:ok, link, author}
    end
  end

  @doc "Свои живые ссылки, новые первыми."
  @spec list(non_neg_integer()) :: [ShortLink.t()]
  def list(user_id) do
    live(DateTime.utc_now())
    |> where([l], l.author_id == ^user_id)
    |> order_by([l], desc: l.inserted_at, desc: l.code)
    |> Repo.all()
  end

  @doc "Удалить свою ссылку. Нет такой или она чужая — тоже `:ok`."
  @spec delete(non_neg_integer(), String.t()) :: :ok
  def delete(user_id, code) when is_binary(code) do
    with {:ok, code} <- ShortCode.canonical(code, @code_length) do
      Repo.delete_all(from l in ShortLink, where: l.code == ^code and l.author_id == ^user_id)
    end

    :ok
  end

  # --- Администратор (панель, Р298) ---

  @doc """
  Живые ссылки для панели, новые первыми: `query` — часть цели или код, `author_id` — чьи; не больше
  `limit`. Автор — `username` и `display_name`.
  """
  @spec admin_list(keyword()) :: [map()]
  def admin_list(opts \\ []) do
    query = opts |> Keyword.get(:query, "") |> String.trim()
    limit = Keyword.get(opts, :limit, 100)

    live(DateTime.utc_now())
    |> join(:left, [l], u in User, on: u.id == l.author_id)
    |> filter_query(query)
    |> filter_author(Keyword.get(opts, :author_id))
    |> order_by([l], desc: l.inserted_at, desc: l.code)
    |> limit(^limit)
    |> select([l, u], %{
      code: l.code,
      external: l.external,
      target: l.target,
      author_id: l.author_id,
      username: u.username,
      display_name: u.display_name,
      inserted_at: l.inserted_at,
      expires_at: l.expires_at
    })
    |> Repo.all()
  end

  @doc "Сколько живых ссылок: всего и на чужие сайты."
  @spec counts() :: %{total: non_neg_integer(), external: non_neg_integer()}
  def counts do
    live(DateTime.utc_now())
    |> select([l], %{total: count(l.code), external: filter(count(l.code), l.external)})
    |> Repo.one()
  end

  @doc "Удалить ссылку администратором — в журнал инстанса: код, автор, сайт чужой ссылки."
  @spec admin_delete(Audit.actor(), String.t()) :: :ok | {:error, Error.t()}
  def admin_delete(actor, code) do
    with {:ok, code} <- canonical(code) do
      Repo.transaction(fn ->
        case Repo.delete_all(from(l in ShortLink, where: l.code == ^code, select: l)) do
          {1, [link]} ->
            Audit.instance!(actor, %{
              kind: "short_link.delete",
              target_kind: "user",
              target_id: link.author_id,
              changes: %{"code" => [code, nil], "site" => [site(link), nil]}
            })

          {0, _} ->
            Repo.rollback(not_found())
        end
      end)
      |> case do
        {:ok, _} -> :ok
        {:error, error} -> {:error, error}
      end
    end
  end

  @doc "Удалить все ссылки человека администратором — в журнал инстанса: сколько. Ответ — сколько ушло."
  @spec admin_delete_all(Audit.actor(), non_neg_integer()) :: {:ok, non_neg_integer()}
  def admin_delete_all(actor, author_id) do
    Repo.transaction(fn ->
      {count, _} = Repo.delete_all(from l in ShortLink, where: l.author_id == ^author_id)

      if count > 0 do
        Audit.instance!(actor, %{
          kind: "short_link.delete_all",
          target_kind: "user",
          target_id: author_id,
          changes: %{"links" => [count, 0]}
        })
      end

      count
    end)
  end

  @doc "Просроченные — уборка (`Kitsulan.Janitor`). Сколько удалено."
  @spec sweep() :: non_neg_integer()
  def sweep do
    {count, _} = Repo.delete_all(from l in ShortLink, where: l.expires_at < ^DateTime.utc_now())
    count
  end

  @doc """
  Своя короткая ссылка в тексте (Р340) — для превью ссылок: адрес своего имени (`PHX_HOST`) на `/s/`
  или `/d/`. `:not_short` — чужой адрес или не короткая; `{:url, цель}` — живая на чужой сайт;
  `{:path, путь}` — живая на свой адрес; `:gone` — код входа или ключа (`/d/`), нет или срок вышел.
  """
  @spec unwrap(String.t()) :: :not_short | {:url, String.t()} | {:path, String.t()} | :gone
  def unwrap(url) when is_binary(url) do
    with %URI{host: host, path: path} when is_binary(host) and is_binary(path) <- URI.parse(url),
         true <- own_host?(host),
         [_, kind, code] <- Regex.run(~r{^/([sSdD])/([A-Za-z0-9-]+)/?$}, path) do
      case {String.downcase(kind), resolve(code)} do
        {"s", {:ok, %ShortLink{external: true, target: target}}} -> {:url, target}
        {"s", {:ok, %ShortLink{target: target}}} -> {:path, target}
        _ -> :gone
      end
    else
      _ -> :not_short
    end
  end

  # --- Цель ---

  @doc """
  Проверка цели: `{:ok, чужая?, цель}` или INVALID_ARGUMENT у поля. Свой путь — от `/`, без `//` в
  начале, обратной косой черты, пробелов и управляющих знаков, не на `/s/` и `/d/`. Чужой адрес —
  `http`/`https`, имя сервера в ASCII (IDN — punycode, как его отдаёт `URL` браузера), без
  `user:pass@`, не на `/s/` и `/d/` своего имени. До #{@max_target} знаков.
  """
  @spec check_target(target() | nil) :: {:ok, boolean(), String.t()} | {:error, Error.t()}
  def check_target({:path, path}) when is_binary(path) do
    with :ok <- length_ok(path, "path"),
         :ok <- plain(path, "path"),
         {:ok, %URI{scheme: nil, host: nil, path: "/" <> _}} <- URI.new(path),
         false <- String.starts_with?(path, "//"),
         false <- webhook_path?(path),
         false <- link_path?(path) do
      {:ok, false, path}
    else
      {:error, %Error{} = error} -> {:error, error}
      _ -> {:error, invalid("path", "Путь своего адреса: от «/», без «//» в начале")}
    end
  end

  def check_target({:url, url}) when is_binary(url) do
    with :ok <- length_ok(url, "url"),
         :ok <- plain(url, "url"),
         {:ok, %URI{scheme: scheme, host: host, userinfo: nil} = uri}
         when is_binary(scheme) and is_binary(host) and host != "" <- URI.new(url),
         true <- String.downcase(scheme) in ["http", "https"],
         false <- webhook_path?(url),
         false <- own_link?(uri) do
      {:ok, true, url}
    else
      {:error, %Error{} = error} -> {:error, error}
      _ -> {:error, invalid("url", "Адрес сайта: http или https, без имени и пароля в адресе")}
    end
  end

  def check_target(_),
    do: {:error, Error.invalid("target", "Нужен путь или адрес", reason: :required)}

  @doc "Имя сервера чужой ссылки (как в адресе — ASCII); у своей — nil."
  @spec site(ShortLink.t() | map()) :: String.t() | nil
  def site(%{external: true, target: url}), do: URI.parse(url).host
  def site(_), do: nil

  # --- Внутреннее ---

  defp live(now) do
    from l in ShortLink, where: is_nil(l.expires_at) or l.expires_at > ^now
  end

  defp insert!(_user_id, _external, _target, _now, 0),
    do: raise("короткая ссылка: не нашёлся свободный код")

  defp insert!(user_id, external, target, now, attempts) do
    link = %{
      code: ShortCode.new(@code_length),
      author_id: user_id,
      external: external,
      target: target,
      expires_at: if(external, do: DateTime.add(now, @external_ttl_s, :second)),
      inserted_at: now
    }

    case Repo.insert_all(ShortLink, [link], on_conflict: :nothing, conflict_target: [:code]) do
      {1, _} -> struct!(ShortLink, link)
      {0, _} -> insert!(user_id, external, target, now, attempts - 1)
    end
  end

  defp external_allowed(false), do: :ok

  defp external_allowed(true) do
    if Instance.settings().external_short_links,
      do: :ok,
      else:
        {:error,
         Error.new(:failed_precondition, "Короткие ссылки на чужие сайты выключены на сервере",
           reason: :external_links_disabled
         )}
  end

  defp length_ok(value, field) do
    cond do
      value == "" ->
        {:error, Error.invalid(field, "Пусто", reason: :required)}

      String.length(value) > @max_target ->
        {:error,
         Error.invalid(field, "Длиннее #{@max_target} знаков",
           reason: :too_long,
           params: %{"max" => @max_target}
         )}

      true ->
        :ok
    end
  end

  # Без пробелов, управляющих знаков и обратной косой черты: браузеры читают их по-разному.
  defp plain(value, field) do
    if String.match?(value, ~r/[\s\x00-\x1F\x7F\\]/u),
      do: {:error, invalid(field, "Без пробелов, управляющих знаков и «\\»")},
      else: :ok
  end

  # Р408. Не сохранять токен вебхука как открытую цель сокращателя.
  defp webhook_path?(path), do: Regex.match?(~r/klw_[a-zA-Z0-9_-]{43}/, URI.decode(path))

  defp link_path?(path) do
    lower = String.downcase(path)
    String.starts_with?(lower, ["/s/", "/d/"]) or lower in ["/s", "/d"]
  end

  # Адрес своего имени (`PHX_HOST`) на `/s/` или `/d/` — петля через страницы-предупреждения.
  defp own_link?(%URI{host: host, path: path}), do: own_host?(host) and link_path?(path || "/")

  defp own_host?(host) do
    own = KitsulanWeb.Endpoint.config(:url)[:host]
    is_binary(own) and String.downcase(host) == String.downcase(own)
  end

  defp filter_query(q, ""), do: q

  defp filter_query(q, query) do
    pattern = "%" <> String.replace(query, ~r/[\\%_]/, "\\\\\\0") <> "%"

    case ShortCode.canonical(query, @code_length) do
      {:ok, code} -> where(q, [l], ilike(l.target, ^pattern) or l.code == ^code)
      :error -> where(q, [l], ilike(l.target, ^pattern))
    end
  end

  defp filter_author(q, nil), do: q
  defp filter_author(q, author_id), do: where(q, [l], l.author_id == ^author_id)

  defp canonical(code) do
    case ShortCode.canonical(code, @code_length) do
      {:ok, code} -> {:ok, code}
      :error -> {:error, not_found()}
    end
  end

  defp invalid(field, text), do: Error.invalid(field, text, reason: :bad_format)

  defp limit_error do
    Error.new(:limit_exceeded, "Коротких ссылок уже #{@max_per_user} — удалите ненужные",
      reason: :short_link_limit,
      params: %{"max" => @max_per_user}
    )
  end

  defp not_found, do: Error.new(:not_found, "Ссылки нет или срок вышел")
end
