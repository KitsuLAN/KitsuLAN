defmodule Kitsulan.Guilds.Directory do
  @moduledoc "Локальный каталог Р417. Все изменения, включая вступление, упорядочены процессом сообщества."
  use Ecto.Schema
  import Ecto.Query
  alias Kitsulan.{Audit, Error, Identity, Repo, Snowflake}
  alias Kitsulan.Guilds.{Ban, Commands, Guild, Member, Server}

  @primary_key {:guild_id, :id, autogenerate: false}
  schema "guild_directory" do
    field :version, :integer
    field :status, Ecto.Enum, values: [:pending, :approved, :rejected, :removed]
    field :description, :string
    field :category, :string
    field :language, :string
    field :tags, {:array, :string}
    field :search_text, :string
    field :share_with_partners, :boolean, default: false
  end

  @categories ~w(gaming music entertainment education technology creators anime movies other)
  @page 24
  @max_id 9_223_372_036_854_775_807
  defp denied, do: {:error, Error.new(:permission_denied, "Действие недоступно")}
  defp invalid, do: {:error, Error.invalid("directory", "Проверьте параметры каталога")}
  defp normalize(s), do: s |> String.normalize(:nfc) |> String.trim() |> String.downcase()
  defp language?(s), do: Regex.match?(~r/\A[a-z]{2,3}(?:-[a-z]{2})?\z/, s)

  defp text?(s, min, max),
    do:
      byte_size(s) <= max * 8 and String.length(s) in min..max and
        not Regex.match?(~r/[\p{Cc}\x{202a}-\x{202e}\x{2066}-\x{2069}]/u, s)

  def clear(id), do: Repo.delete_all(from d in __MODULE__, where: d.guild_id == ^id)

  def published?(id, version) when version in 1..@max_id,
    do:
      Repo.exists?(
        from d in __MODULE__,
          where: d.guild_id == ^id and d.version == ^version and d.status == :approved
      )

  def published?(_, _), do: false

  def list(user, r) do
    q = normalize(r.query)
    lang = normalize(r.language)

    cond do
      r.view == :DIRECTORY_VIEW_PENDING and not Identity.admin?(user) ->
        denied()

      r.view not in [
        :DIRECTORY_VIEW_OWNED,
        :DIRECTORY_VIEW_PUBLIC,
        :DIRECTORY_VIEW_PENDING,
        :DIRECTORY_VIEW_PARTNERS
      ] or
        r.shared_guild_id > @max_id or
        (r.shared_guild_id > 0 and r.view != :DIRECTORY_VIEW_PUBLIC) or r.before_id > @max_id or
        not text?(q, 0, 100) or
        r.category not in ["" | @categories] or
          (lang != "" and not language?(lang)) ->
        invalid()

      r.view == :DIRECTORY_VIEW_PARTNERS ->
        Kitsulan.Guilds.DirectoryPeers.search(r, q, lang)

      true ->
        base =
          from g in Guild,
            left_join: d in __MODULE__,
            on: d.guild_id == g.id,
            left_join: m in Member,
            on: m.guild_id == g.id and m.user_id == ^user.id,
            left_join: b in Ban,
            on:
              b.guild_id == g.id and b.user_id == ^user.id and
                (is_nil(b.expires_at) or b.expires_at > ^DateTime.utc_now()),
            where: is_nil(g.deleted_at),
            order_by: [desc: g.id],
            limit: @page + 1,
            select:
              {%{
                 guild_id: g.id,
                 name: g.name,
                 nsfw: g.nsfw,
                 content_warning: g.content_warning,
                 warning_text: g.content_warning_text,
                 member: not is_nil(m.user_id),
                 joinable: not g.invites_paused and is_nil(b.user_id)
               }, d}

        base =
          case r.view do
            :DIRECTORY_VIEW_OWNED -> where(base, [g], g.owner_id == ^user.id)
            :DIRECTORY_VIEW_PENDING -> where(base, [_, d], d.status == :pending)
            :DIRECTORY_VIEW_PUBLIC -> where(base, [_, d], d.status == :approved)
          end

        base =
          if r.shared_guild_id > 0,
            do: where(base, [g, d], g.id == ^r.shared_guild_id and d.share_with_partners),
            else: base

        base = if r.before_id > 0, do: where(base, [g], g.id < ^r.before_id), else: base

        base =
          if q != "",
            do: where(base, [_, d], fragment("strpos(?, ?) > 0", d.search_text, ^q)),
            else: base

        base = if lang != "", do: where(base, [_, d], d.language == ^lang), else: base
        base = if r.category != "", do: where(base, [_, d], d.category == ^r.category), else: base
        {rows, extra} = Enum.split(Repo.all(base), @page)
        cursor = if extra == [], do: 0, else: elem(List.last(rows), 0).guild_id
        {:ok, rows, cursor}
    end
  end

  def command(uid, op, %{guild_id: id} = r) when id in 1..@max_id do
    # Не поднимаем процесс произвольного сообщества по чужому ID.
    # После маршрутизации авторитетная проверка повторяется в процессе.
    cond do
      op == :join and not published?(id, r.version) ->
        {:error, Error.new(:not_found, "Карточка недоступна")}

      op == :join ->
        Server.run(id, {Commands, :join_from_directory, [uid, r]})

      op != :review and
          not Repo.exists?(
            from g in Guild, where: g.id == ^id and g.owner_id == ^uid and is_nil(g.deleted_at)
          ) ->
        denied()

      true ->
        Server.run(id, {__MODULE__, :change, [uid, op, r]})
    end
  end

  def command(_, _, _), do: invalid()

  def change(%{guild: g} = state, uid, op, r) do
    cond do
      op != :review and g.owner_id != uid ->
        denied()

      op == :review and not Identity.admin?(Repo.get!(Identity.User, uid)) ->
        denied()

      true ->
        row = Repo.get(__MODULE__, g.id) || %__MODULE__{guild_id: g.id, version: 0}

        if r.version != row.version do
          {:error, Error.new(:conflict, "Карточка изменилась", reason: :version_changed)}
        else
          with {:ok, attrs} <- transition(op, row, r, g) do
            Repo.transaction(fn ->
              if attrs do
                row
                |> Ecto.Changeset.change(Map.put(attrs, :version, Snowflake.next_id()))
                |> Repo.insert_or_update!()
              else
                clear(g.id)
              end

              Audit.instance!({:rpc, uid}, %{
                kind: "directory.#{op}",
                target_kind: "guild",
                target_id: g.id,
                changes: %{"status" => [row.status, attrs && attrs.status]}
              })
            end)

            listed = match?(%{status: :approved}, attrs)

            if g.media_filter_required == listed do
              {:ok, :ok, state, []}
            else
              guild = %{g | media_filter_required: listed}
              {:ok, :ok, %{state | guild: guild}, [{:guild_updated, guild}]}
            end
          end
        end
    end
  end

  defp transition(:withdraw, %{version: v}, _, _) when v > 0, do: {:ok, nil}

  defp transition(:review, %{status: status, share_with_partners: share}, r, _) do
    case {status, r.decision} do
      {:pending, :DIRECTORY_STATUS_APPROVED} when r.approve_sharing == share ->
        {:ok, %{status: :approved}}

      {:pending, :DIRECTORY_STATUS_REJECTED} ->
        {:ok, %{status: :rejected}}

      {:approved, :DIRECTORY_STATUS_REMOVED} ->
        {:ok, %{status: :removed}}

      _ ->
        invalid()
    end
  end

  defp transition(:submit, _, %{details: %{} = d}, g), do: details(d, g.name)
  defp transition(_, _, _, _), do: invalid()

  def details(d, name) do
    description = d.description |> String.replace(~r/[\r\n]+/, " ") |> String.trim()
    language = normalize(d.language)
    tags = Enum.map(d.tags, &normalize/1)

    if text?(description, 10, 300) and d.category in @categories and language?(language) and
         length(tags) <= 10 and Enum.uniq(tags) == tags and
         Enum.all?(tags, &(text?(&1, 2, 30) and not String.contains?(&1, ","))) do
      {:ok,
       %{
         share_with_partners: d.share_with_partners,
         description: description,
         language: language,
         tags: tags,
         category: d.category,
         status: :pending,
         search_text: normalize(Enum.join([name, description | tags], "\n"))
       }}
    else
      invalid()
    end
  end
end
