# SPDX-License-Identifier: AGPL-3.0-or-later
# По образцу карточки сообщества панели администратора Fluxer (fluxer_admin,
# src/templates/pages/guild_detail.rs и guild_detail_tabs, © Fluxer Platform AB, AGPL-3.0-or-later).
defmodule KitsulanWeb.Admin.GuildLive do
  @moduledoc """
  Карточка сообщества в панели администратора (Р298), только просмотр: владелец, наследники, его файлы
  на узле Kitsunebi (Р299, фоном), каналы по категориям с файлами каждого (Р300, из сообщений),
  последние жалобы в нём (Р365), участники страницами и журнал сообщества. Менять сообщество — дело его владельца и
  модераторов в клиенте.
  """

  use KitsulanWeb, :admin_live

  alias Kitsulan.Admin
  alias Kitsulan.Reports.Review
  alias KitsulanWeb.Admin.JournalComponent

  @members_page 50
  # Последних жалоб в сообществе в карточке (Р365).
  @reports 5

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    with {guild_id, ""} <- Integer.parse(id),
         {:ok, card} <- Admin.guild(guild_id) do
      socket =
        socket
        |> assign(guild_id: guild_id, card: card, page_title: card.view.guild.name, members: [])
        |> assign(reports: Review.list(%{status: :all, guild_id: guild_id}, 0, @reports))
        |> assign(files: :loading, channel_files: %{})
        |> load_members(0)

      {:ok, if(connected?(socket), do: ask_files(socket), else: socket)}
    else
      _ -> {:ok, assign(socket, card: nil, page_title: t(:guild_not_found))}
    end
  end

  # Файлы сообщества — неймспейс его вложений на узле; по каналам — из сообщений (Р300).
  defp ask_files(socket) do
    namespace = Kitsulan.Files.namespace(socket.assigns.guild_id, 0)
    channel_ids = Enum.map(socket.assigns.card.channels, & &1.id)

    socket
    |> start_async(:files, fn ->
      with {:ok, usage} <- Kitsulan.Files.Node.usage([namespace]), do: {:ok, usage[namespace]}
    end)
    |> start_async(:channel_files, fn -> Admin.channel_files(channel_ids) end)
  end

  @impl true
  def handle_async(:files, {:ok, {:ok, files}}, socket),
    do: {:noreply, assign(socket, files: files)}

  def handle_async(:files, _result, socket), do: {:noreply, assign(socket, files: :unknown)}

  def handle_async(:channel_files, {:ok, files}, socket),
    do: {:noreply, assign(socket, channel_files: files)}

  def handle_async(:channel_files, _result, socket), do: {:noreply, socket}

  @impl true
  def handle_event("delete_thread", %{"id" => id}, socket) do
    guild_id = socket.assigns.guild_id

    case Admin.delete_thread({:panel, socket.assigns.admin.id}, guild_id, String.to_integer(id)) do
      :ok ->
        {:ok, card} = Admin.guild(guild_id)
        {:noreply, socket |> put_flash(:info, t(:thread_deleted_flash)) |> assign(card: card)}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, error.message)}
    end
  end

  def handle_event("more_members", _params, socket),
    do: {:noreply, load_members(socket, List.last(socket.assigns.members).user.id)}

  defp load_members(socket, after_id) do
    found = Admin.guild_members(socket.assigns.guild_id, @members_page + 1, after_id)

    assign(socket,
      members: socket.assigns.members ++ Enum.take(found, @members_page),
      more_members: length(found) > @members_page
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:guilds} flash={@flash}>
      <.link
        navigate={~p"/admin/guilds"}
        class="mb-2 inline-flex items-center gap-1 rounded text-sm text-neutral-600 hover:text-neutral-900"
      >
        <span aria-hidden="true">←</span> {t(:back_to_guilds)}
      </.link>

      <p :if={is_nil(@card)} class="py-16 text-center text-sm text-neutral-500">{t(:guild_not_found)}</p>

      <%= if @card do %>
        <% view = @card.view %>
        <% guild = view.guild %>
        <.page_header title={guild.name} description={if guild.description != "", do: guild.description}>
          <:actions>
            <.badge :if={guild.deleted_at} variant={:danger}>{t(:mark_guild_deleted)}</.badge>
          </:actions>
        </.page_header>

        <p
          :if={guild.deleted_at}
          class="mb-4 rounded-lg border border-red-200 bg-red-50 px-4 py-3 text-sm text-red-800"
        >
          {t(:guild_deleted_note)}
        </p>

        <div class="grid gap-4 lg:grid-cols-2">
          <.section_card id="guild-info" title={t(:guild_info_title)}>
            <dl class="flex flex-col gap-2">
              <.data_field label={t(:guild_id)}><span class="font-mono">{guild.id}</span></.data_field>
              <.data_field label={t(:guild_owner_label)}>
                <.person_link :if={view.owner} user={view.owner} />
              </.data_field>
              <.data_field label={t(:guild_created)}>{when_text(guild.inserted_at)}</.data_field>
              <.data_field :if={guild.deleted_at} label={t(:guild_deleted_at)}>
                {when_text(guild.deleted_at)}
              </.data_field>
              <.data_field label={t(:guild_members)}>{view.members}</.data_field>
              <.data_field label={t(:guild_channels)}>{view.channels}</.data_field>
              <.data_field label={t(:guild_files)}>
                <span id="guild-files">{files_text(@files)}</span>
              </.data_field>
              <.data_field label={t(:guild_invites)}>
                {if guild.invites_paused, do: t(:guild_invites_paused), else: t(:guild_invites_active)}
              </.data_field>
              <.data_field label={t(:guild_join_from_home)}>
                {if guild.join_from_home, do: t(:yes), else: t(:no)}
              </.data_field>
              <.data_field label={t(:guild_heirs)}>
                <span :if={@card.heirs == []}>{t(:guild_heirs_none)}</span>
                <ol :if={@card.heirs != []} class="flex flex-col gap-1">
                  <li :for={heir <- @card.heirs}><.person_link user={heir} /></li>
                </ol>
              </.data_field>
              <.data_field label={t(:guild_inherit_after)}>
                {if guild.inherit_after_days == 0,
                  do: t(:guild_inherit_off),
                  else: t(:guild_inherit_days, days: guild.inherit_after_days)}
              </.data_field>
            </dl>
          </.section_card>

          <.section_card id="guild-channels" title={t(:channels_title)}>
            <p :if={@card.channels == []} class="text-sm text-neutral-500">{t(:channels_empty)}</p>
            <div :for={{category, channels} <- channel_tree(@card.channels)} class="flex flex-col gap-1">
              <h3 class="text-xs uppercase tracking-wider text-neutral-500">
                {if category, do: category.name, else: t(:channels_uncategorized)}
              </h3>
              <ul class="flex flex-col divide-y divide-neutral-200">
                <li
                  :for={channel <- channels}
                  id={"channel-#{channel.id}"}
                  class="flex flex-wrap items-center gap-2 py-1.5 text-sm"
                >
                  <span class="text-neutral-900">{channel.name}</span>
                  <.badge>{channel_kind(channel.kind)}</.badge>
                  <.badge :if={channel.public_archive} variant={:info}>{t(:channel_archive)}</.badge>
                  <.badge :if={channel.nsfw} variant={:warning}>{t(:channel_nsfw)}</.badge>
                  <span :if={files = @channel_files[channel.id]} class="ml-auto text-xs text-neutral-500">
                    {t(:count_bytes, count: files.files, bytes: size_text(files.bytes))}
                  </span>
                </li>
              </ul>
            </div>
          </.section_card>
        </div>

        <div class="mt-4">
          <.section_card id="guild-threads" title={t(:threads_title)}>
            <p :if={@card.threads == []} class="text-sm text-neutral-500">{t(:threads_empty)}</p>
            <ul :if={@card.threads != []} class="flex flex-col divide-y divide-neutral-200">
              <li
                :for={thread <- @card.threads}
                id={"thread-#{thread.id}"}
                class="flex flex-wrap items-center gap-2 py-1.5 text-sm"
              >
                <span class="text-neutral-900">{thread.name}</span>
                <span class="text-xs text-neutral-500">
                  {t(:thread_in, channel: thread_parent(@card.channels, thread.parent_id))}
                </span>
                <.badge>{thread_kind(thread.kind)}</.badge>
                <.badge :if={thread.archived} variant={:info}>{t(:thread_archived)}</.badge>
                <.badge :if={thread.locked} variant={:warning}>{t(:thread_locked)}</.badge>
                <span class="ml-auto text-xs text-neutral-500">
                  {t(:thread_messages, count: thread.message_count)}
                </span>
                <.button
                  variant={:danger}
                  phx-click="delete_thread"
                  phx-value-id={thread.id}
                  data-confirm={t(:thread_delete_confirm)}
                >
                  {t(:thread_delete)}
                </.button>
              </li>
            </ul>
          </.section_card>
        </div>

        <div class="mt-4">
          <.section_card id="guild-reports" title={t(:guild_reports_title)}>
            <.reports_brief reports={@reports} all={~p"/admin/reports?#{[status: "all", guild: @guild_id]}"} />
          </.section_card>
        </div>

        <div class="mt-4">
          <.section_card id="guild-members" title={t(:members_title)}>
            <p :if={@members == []} class="text-sm text-neutral-500">{t(:members_empty)}</p>
            <.table :if={@members != []} id="members" rows={@members} row_id={&"member-#{&1.user.id}"}>
              <:col :let={member} label={t(:col_person)}>
                <div class="flex flex-wrap items-center gap-2">
                  <.person_link user={member.user} />
                  <.badge :if={member.user.id == guild.owner_id}>{t(:guild_owner)}</.badge>
                </div>
              </:col>
              <:col :let={member} label={t(:col_joined)} muted>{when_text(member.joined_at)}</:col>
            </.table>
            <div :if={@more_members}>
              <.button phx-click="more_members">{t(:more)}</.button>
            </div>
          </.section_card>
        </div>

        <div class="mt-4">
          <.section_card
            id="guild-journal"
            title={t(:guild_journal_title)}
            description={t(:guild_journal_intro)}
          >
            <.live_component module={JournalComponent} id="journal" scope={{:guild, guild.id}} page={20} />
          </.section_card>
        </div>
      <% end %>
    </Layouts.app>
    """
  end

  # Каналы по категориям, как в клиенте: сначала без категории, потом категории по месту. Канал,
  # чья категория удалена, — без категории.
  defp channel_tree(channels) do
    {categories, others} = Enum.split_with(channels, &(&1.kind == :category))
    category_ids = MapSet.new(categories, & &1.id)

    by_parent =
      Enum.group_by(others, &if(MapSet.member?(category_ids, &1.parent_id), do: &1.parent_id))

    top = if by_parent[nil], do: [{nil, by_parent[nil]}], else: []
    top ++ for(category <- categories, do: {category, Map.get(by_parent, category.id, [])})
  end

  defp files_text(:loading), do: "…"
  defp files_text(:unknown), do: "—"

  defp files_text(files),
    do:
      t(:guild_files_value,
        count: files["files"],
        bytes: size_text(files["bytes"]),
        node: size_text(files["node_bytes"])
      )

  defp channel_kind(:text), do: t(:channel_text)
  defp channel_kind(:broadcast), do: t(:channel_broadcast)
  defp channel_kind(:stage), do: t(:channel_stage)
  defp channel_kind(:voice), do: t(:channel_voice)
  defp channel_kind(:forum), do: t(:channel_forum)
  defp channel_kind(:media), do: t(:channel_media)
  defp channel_kind(:news), do: t(:channel_news)
  defp channel_kind(:releases), do: t(:channel_releases)
  defp channel_kind(:category), do: t(:channel_category)

  # Ветки (Р360): канал ветки — по имени из карточки; вид — словами.
  defp thread_parent(channels, parent_id) do
    case Enum.find(channels, &(&1.id == parent_id)) do
      nil -> "—"
      channel -> "#" <> channel.name
    end
  end

  defp thread_kind(:public), do: t(:thread_public)
  defp thread_kind(:private), do: t(:thread_private)
  defp thread_kind(:announcement), do: t(:thread_announcement)
end
