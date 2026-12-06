# SPDX-License-Identifier: AGPL-3.0-or-later
# По образцу карточки жалобы панели администратора Fluxer (fluxer_admin,
# src/templates/pages/report_detail.rs, © Fluxer Platform AB, AGPL-3.0-or-later).
defmodule KitsulanWeb.Admin.ReportLive do
  @moduledoc """
  Карточка жалобы в панели администратора (Р365): причина и кто пожаловался, ответы словами формы,
  снимок — сообщения вокруг, профиль, сообщество — и файлы снимка (паспорт на один файл на час,
  `Kitsulan.Files.admin_download/3`). Действия — решить, удалить сообщение, перейти к человеку или
  сообществу, удалить жалобу; заметки администраторов. Каждое действие — в журнал инстанса.
  """

  use KitsulanWeb, :admin_live

  import KitsulanWeb.Admin.Text, only: [t: 1, t: 2, report_reason: 1]

  alias Kitsulan.{Error, Files}
  alias Kitsulan.Reports.{Evidence, Review}

  @resolutions %{
    "actioned" => :actioned,
    "no_violation" => :no_violation,
    "duplicate" => :duplicate
  }

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Integer.parse(id) do
      {report_id, ""} -> {:ok, socket |> assign(report_id: report_id) |> load()}
      _ -> {:ok, assign(socket, card: nil, page_title: t(:report_not_found))}
    end
  end

  defp load(socket) do
    case Review.card(socket.assigns.report_id) do
      {:ok, card} ->
        assign(socket,
          card: card,
          page_title: kind_title(card.report.target),
          urls: urls(card.report.evidence, socket.assigns.admin.id)
        )

      {:error, _} ->
        assign(socket, card: nil, page_title: t(:report_not_found))
    end
  end

  # Файлы снимка, которые жалоба держит и которые есть на узле.
  defp urls(evidence, admin_id) do
    for %{"ns" => ns, "blake3" => hex, "kept" => true} = file <- Evidence.files(evidence),
        file["copy"] != false,
        {:ok, url} <- [Files.admin_download(admin_id, ns, hex)],
        into: %{},
        do: {{ns, hex}, url}
  end

  defp actor(socket), do: {:panel, socket.assigns.admin.id}

  @impl true
  def handle_event("resolve", %{"resolution" => resolution}, socket) do
    case Map.fetch(@resolutions, resolution) do
      {:ok, value} ->
        result = Review.resolve(actor(socket), socket.assigns.report_id, value)
        {:noreply, done(socket, result, t(:report_resolved))}

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("delete_message", _params, socket) do
    case Review.delete_message(actor(socket), socket.assigns.report_id) do
      {:ok, 1} -> {:noreply, done(socket, :ok, t(:report_message_deleted))}
      {:ok, 0} -> {:noreply, done(socket, :ok, t(:report_message_already_gone))}
      error -> {:noreply, done(socket, error, nil)}
    end
  end

  def handle_event("delete", _params, socket) do
    case Review.delete(actor(socket), socket.assigns.report_id) do
      :ok ->
        {:noreply,
         socket |> put_flash(:info, t(:report_deleted)) |> push_navigate(to: ~p"/admin/reports")}

      error ->
        {:noreply, done(socket, error, nil)}
    end
  end

  def handle_event("note", %{"body" => body}, socket) do
    body = String.slice(body, 0, Review.max_note() + 1)
    result = Review.add_note(actor(socket), socket.assigns.report_id, body)
    {:noreply, done(socket, result, t(:report_note_added))}
  end

  defp done(socket, {:error, %Error{} = error}, _message),
    do: socket |> put_flash(:error, error.message) |> load()

  defp done(socket, _ok, message), do: socket |> put_flash(:info, message) |> load()

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:reports} flash={@flash}>
      <.link
        navigate={~p"/admin/reports"}
        class="mb-2 inline-flex items-center gap-1 rounded text-sm text-neutral-600 hover:text-neutral-900"
      >
        <span aria-hidden="true">←</span> {t(:back_to_reports)}
      </.link>

      <p :if={is_nil(@card)} class="py-16 text-center text-sm text-neutral-500">{t(:report_not_found)}</p>

      <%= if @card do %>
        <% report = @card.report %>
        <% evidence = report.evidence %>
        <.page_header title={kind_title(report.target)} description={report_reason(report.reason)}>
          <:actions>
            <div class="flex flex-wrap items-center gap-2">
              <.badge :if={report.urgent} variant={:danger}>{t(:report_urgent)}</.badge>
              <.report_state report={report} />
            </div>
          </:actions>
        </.page_header>

        <div class="grid gap-4 lg:grid-cols-2">
          <.section_card id="report-info" title={t(:report_info_title)}>
            <dl class="flex flex-col gap-2">
              <.data_field label={t(:report_id)}><span class="font-mono">{report.id}</span></.data_field>
              <.data_field label={t(:report_reason)}>
                {report_reason(report.reason)}
                <span class="font-mono text-xs text-neutral-500">{report.reason}</span>
              </.data_field>
              <.data_field label={t(:report_from)}>
                <.someone users={@card.users} id={report.reporter_id} />
              </.data_field>
              <.data_field label={t(:report_at)}>{when_text(report.inserted_at)}</.data_field>
              <.data_field label={t(:report_locale)}>{report.locale}</.data_field>
              <.data_field :if={report.reported_user_id} label={t(:report_person)}>
                <.someone users={@card.users} id={report.reported_user_id} />
              </.data_field>
              <.data_field :if={report.guild_id} label={t(:report_guild)}>
                <.link navigate={~p"/admin/guilds/#{report.guild_id}"} class="hover:underline">
                  {guild_name(@card.guild, evidence) || report.guild_id}
                </.link>
              </.data_field>
              <.data_field :if={report.target == :message} label={t(:report_channel)}>
                <span :if={evidence["channel"]["direct"]}>{t(:report_direct)}</span>
                <span :if={!evidence["channel"]["direct"]}>#{evidence["channel"]["name"]}</span>
                <span class="font-mono text-xs text-neutral-500">{report.channel_id}</span>
              </.data_field>
              <.data_field :if={report.target == :message} label={t(:report_message)}>
                <span class="font-mono">{report.message_id}</span>
                <.badge :if={!@card.message_present} variant={:danger}>{t(:report_message_gone)}</.badge>
              </.data_field>
              <.data_field :if={report.invite_code not in [nil, ""]} label={t(:report_invite)}>
                <span class="font-mono">{report.invite_code}</span>
              </.data_field>
              <.data_field :if={report.resolved_at} label={t(:report_resolved_by)}>
                <.someone users={@card.users} id={report.resolved_by_id} />
              </.data_field>
            </dl>
          </.section_card>

          <.section_card id="report-actions" title={t(:report_actions_title)} description={t(:report_actions_intro)}>
            <div class="flex flex-col gap-4">
              <div :if={is_nil(report.resolved_at)} class="flex flex-wrap gap-2">
                <.button variant={:primary} phx-click="resolve" phx-value-resolution="actioned">
                  {t(:report_resolve_actioned)}
                </.button>
                <.button phx-click="resolve" phx-value-resolution="no_violation">
                  {t(:report_resolve_no_violation)}
                </.button>
                <.button phx-click="resolve" phx-value-resolution="duplicate">
                  {t(:report_resolve_duplicate)}
                </.button>
              </div>
              <div :if={report.target == :message and @card.message_present}>
                <.button
                  id="delete-message"
                  variant={:danger}
                  phx-click="delete_message"
                  data-confirm={t(:report_delete_message_confirm)}
                >
                  {t(:report_delete_message)}
                </.button>
              </div>
              <div class="flex flex-col gap-1 text-sm">
                <.link
                  :if={report.reported_user_id}
                  navigate={~p"/admin/people/#{report.reported_user_id}"}
                  class="text-neutral-900 underline"
                >
                  {t(:report_open_person)}
                </.link>
                <span :if={report.reported_user_id} class="text-xs text-neutral-500">
                  {t(:report_open_person_hint)}
                </span>
                <.link
                  :if={report.guild_id}
                  navigate={~p"/admin/guilds/#{report.guild_id}"}
                  class="text-neutral-900 underline"
                >
                  {t(:report_open_guild)}
                </.link>
              </div>
              <div class="border-t border-neutral-200 pt-4">
                <.button id="delete-report" variant={:danger} phx-click="delete" data-confirm={t(:report_delete_confirm)}>
                  {t(:report_delete)}
                </.button>
              </div>
            </div>
          </.section_card>
        </div>

        <div class="mt-4">
          <.section_card id="report-answers" title={t(:report_answers_title)} description={t(:report_answers_intro)}>
            <ol class="flex list-decimal flex-col gap-2 pl-5 text-sm">
              <li :for={answer <- @card.answers}>
                <span class="text-neutral-500">{answer.screen_title}</span>
                <span :if={answer.option} class="block font-medium">{answer.option}</span>
                <ul :if={answer.items != []} class="list-disc pl-5">
                  <li :for={item <- answer.items} class="font-medium">{item}</li>
                </ul>
              </li>
            </ol>
          </.section_card>
        </div>

        <div :if={report.target == :message} class="mt-4">
          <.section_card id="report-messages" title={t(:report_messages_title)} description={t(:report_messages_intro)}>
            <ol class="flex flex-col gap-2">
              <li
                :for={message <- evidence["messages"] || []}
                id={"evidence-#{message["id"]}"}
                class={[
                  "rounded-lg border px-3 py-2 text-sm",
                  if(message["reported"], do: "border-yellow-300 bg-yellow-50", else: "border-neutral-200")
                ]}
              >
                <div class="flex flex-wrap items-center gap-2 text-xs text-neutral-500">
                  <.author :if={message["author_id"]} users={evidence["users"] || %{}} id={message["author_id"]} />
                  <span :if={is_nil(message["author_id"]) and is_nil(message["crosspost"])}>—</span>
                  <.badge :if={message["crosspost"]}>
                    {t(:report_message_crosspost,
                      guild: message["crosspost"]["guild_name"],
                      channel: message["crosspost"]["channel_name"]
                    )}
                  </.badge>
                  <span :if={message["crosspost"]["source_deleted"]}>{t(:report_message_source_gone)}</span>
                  <span>{when_text(div(message["created_at_ms"], 1000))}</span>
                  <span :if={message["edited_at"]}>{t(:report_message_edited)}</span>
                  <span :if={message["reply_to_id"]}>{t(:report_message_reply, id: message["reply_to_id"])}</span>
                  <.badge :if={message["forward"]}>{t(:report_message_forward)}</.badge>
                  <.badge :if={message["reported"]} variant={:warning}>{t(:report_message_reported)}</.badge>
                  <.badge :if={message["reported"] and !@card.message_present} variant={:danger}>
                    {t(:report_message_gone)}
                  </.badge>
                </div>
                <.message_text :if={message["content"] not in [nil, ""]} text={message["content"]} />
                <ul :if={files_of(message) != []} class="mt-1 flex flex-col gap-1">
                  <li :for={{label, file} <- files_of(message)}>
                    <.evidence_file file={file} urls={@urls} label={label} />
                  </li>
                </ul>
                <p :if={(message["embeds"] || []) != [] or (message["stickers"] || []) != []} class="mt-1 text-xs text-neutral-500">
                  <span :if={(message["embeds"] || []) != []}>
                    {t(:report_message_embeds, count: length(message["embeds"]))}
                  </span>
                  <span :if={(message["stickers"] || []) != []}>
                    {t(:report_message_stickers, count: length(message["stickers"]))}
                  </span>
                </p>
              </li>
            </ol>
          </.section_card>
        </div>

        <div :if={evidence["profile"] || evidence["guild"]} class="mt-4 grid gap-4 lg:grid-cols-2">
          <.section_card
            :if={evidence["profile"]}
            id="report-profile"
            title={t(:report_profile_title)}
            description={t(:report_snapshot_intro)}
          >
            <.profile profile={evidence["profile"]} urls={@urls} />
          </.section_card>

          <.section_card
            :if={evidence["guild"]}
            id="report-guild"
            title={t(:report_guild_title)}
            description={t(:report_snapshot_intro)}
          >
            <.guild_snapshot guild={evidence["guild"]} urls={@urls} />
          </.section_card>
        </div>

        <div class="mt-4">
          <.section_card id="report-notes" title={t(:report_notes_title)} description={t(:report_notes_intro)}>
            <p :if={@card.notes == []} class="text-sm text-neutral-500">{t(:report_notes_empty)}</p>
            <ul :if={@card.notes != []} class="flex flex-col divide-y divide-neutral-200">
              <li :for={note <- @card.notes} id={"note-#{note.id}"} class="flex flex-col gap-1 py-2 text-sm">
                <div class="flex flex-wrap items-center gap-2 text-xs text-neutral-500">
                  <.someone users={@card.users} id={note.author_id} />
                  <span>{when_text(note.inserted_at)}</span>
                </div>
                <p class="whitespace-pre-wrap wrap-anywhere">{note.body}</p>
              </li>
            </ul>
            <form id="report-note" phx-submit="note" class="mt-4 flex flex-col gap-2">
              <label class="flex flex-col gap-1.5 text-sm text-neutral-700">
                {t(:report_note_field)}
                <textarea
                  name="body"
                  rows="3"
                  maxlength={Review.max_note()}
                  class="rounded-lg border border-neutral-300 px-3 py-2 text-sm text-neutral-900 focus:border-neutral-500 focus:outline-none focus:ring-2 focus:ring-neutral-300"
                ></textarea>
              </label>
              <div><.button type="submit" variant={:primary}>{t(:report_note_add)}</.button></div>
            </form>
          </.section_card>
        </div>
      <% end %>
    </Layouts.app>
    """
  end

  # Человек по id: карточкой, а учётной записи нет — id.
  attr :users, :map, required: true
  attr :id, :integer, default: nil

  defp someone(%{id: nil} = assigns), do: ~H|<span class="text-neutral-500">—</span>|

  defp someone(assigns) do
    ~H"""
    <.person_link :if={@users[@id]} user={@users[@id]} />
    <span :if={is_nil(@users[@id])} class="text-neutral-500">{t(:report_no_account, id: @id)}</span>
    """
  end

  # Текст сообщения — как написан: переносы строк сохраняются, лишних пробелов шаблона нет.
  attr :text, :string, required: true

  defp message_text(assigns),
    do: ~H|<p class="mt-1 whitespace-pre-wrap wrap-anywhere text-neutral-900">{@text}</p>|

  # Автор сообщения из снимка: ник, отображаемое имя или имя пользователя — как было тогда.
  attr :users, :map, required: true
  attr :id, :integer, required: true

  defp author(assigns) do
    assigns = assign(assigns, :user, assigns.users[Integer.to_string(assigns.id)])

    ~H"""
    <.link navigate={~p"/admin/people/#{@id}"} class="font-medium text-neutral-900 hover:underline">
      {author_name(@user, @id)}
    </.link>
    <span :if={@user && @user["username"]}>@{@user["username"]}</span>
    """
  end

  defp author_name(nil, id), do: Integer.to_string(id)

  defp author_name(user, id) do
    Enum.find([user["nickname"], user["display_name"], user["username"]], &(&1 not in [nil, ""])) ||
      Integer.to_string(id)
  end

  attr :file, :map, required: true
  attr :urls, :map, required: true
  attr :label, :string, required: true

  defp evidence_file(assigns) do
    assigns = assign(assigns, :url, assigns.urls[{assigns.file["ns"], assigns.file["blake3"]}])

    ~H"""
    <span class="flex flex-wrap items-center gap-2 text-xs">
      <span class="font-medium wrap-anywhere text-neutral-900">{@label}</span>
      <span :if={@file["size"]} class="text-neutral-500">{size_text(@file["size"])}</span>
      <a :if={@url} href={@url} target="_blank" rel="noreferrer noopener" class="underline">
        {t(:report_file_open)}
      </a>
      <.badge :if={@file["kept"] != true}>{t(:report_file_not_kept)}</.badge>
      <.badge :if={@file["kept"] == true and @file["copy"] == false} variant={:warning}>
        {t(:report_file_no_copy)}
      </.badge>
    </span>
    """
  end

  # Вложения и картинки превью ссылок одного сообщения: `{подпись, файл}`.
  defp files_of(message) do
    attachments =
      for file <- message["attachments"] || [], do: {file["name"] || file["blake3"], file}

    images =
      for %{"image" => %{"blake3" => _} = image} = embed <- message["embeds"] || [],
          do: {embed["title"] || embed["url"] || image["blake3"], image}

    attachments ++ images
  end

  attr :profile, :map, required: true
  attr :urls, :map, required: true

  defp profile(%{profile: %{"deleted" => true}} = assigns) do
    ~H"""
    <p class="text-sm text-neutral-500">
      {t(:profile_deleted)} <span class="font-mono">{@profile["id"]}</span>
    </p>
    """
  end

  defp profile(assigns) do
    ~H"""
    <dl class="flex flex-col gap-2">
      <.data_field label={t(:profile_username)}>
        <.link navigate={~p"/admin/people/#{@profile["id"]}"} class="hover:underline">@{@profile["username"]}</.link>
      </.data_field>
      <.data_field :if={@profile["display_name"] not in [nil, ""]} label={t(:profile_display_name)}>
        {@profile["display_name"]}
      </.data_field>
      <.data_field :if={@profile["pronouns"] not in [nil, ""]} label={t(:profile_pronouns)}>
        {@profile["pronouns"]}
      </.data_field>
      <.data_field :if={@profile["bio"] not in [nil, ""]} label={t(:profile_bio)}>
        <span class="whitespace-pre-wrap">{@profile["bio"]}</span>
      </.data_field>
      <.data_field :if={@profile["custom_status"]} label={t(:profile_status)}>
        {status_text(@profile["custom_status"])}
      </.data_field>
      <.data_field :if={@profile["avatar"]} label={t(:profile_avatar)}>
        <.evidence_file file={@profile["avatar"]} urls={@urls} label={t(:profile_avatar)} />
      </.data_field>
      <.data_field :if={@profile["banner"]} label={t(:profile_banner)}>
        <.evidence_file file={@profile["banner"]} urls={@urls} label={t(:profile_banner)} />
      </.data_field>
      <.data_field :if={@profile["member"] && @profile["member"]["nickname"] not in [nil, ""]} label={t(:profile_nickname)}>
        {@profile["member"]["nickname"]}
      </.data_field>
      <.data_field :if={@profile["member"]} label={t(:profile_joined)}>
        {when_text(@profile["member"]["joined_at"])}
      </.data_field>
    </dl>
    """
  end

  defp status_text(%{"text" => text, "emoji" => emoji}) when is_binary(emoji) and emoji != "",
    do: "#{emoji} #{text}"

  defp status_text(%{"text" => text}), do: text
  defp status_text(_status), do: ""

  attr :guild, :map, required: true
  attr :urls, :map, required: true

  defp guild_snapshot(assigns) do
    ~H"""
    <dl class="flex flex-col gap-2">
      <.data_field label={t(:guild_name)}>
        <.link navigate={~p"/admin/guilds/#{@guild["id"]}"} class="hover:underline">{@guild["name"]}</.link>
      </.data_field>
      <.data_field :if={@guild["description"] not in [nil, ""]} label={t(:guild_description)}>
        <span class="whitespace-pre-wrap">{@guild["description"]}</span>
      </.data_field>
      <.data_field label={t(:guild_owner_field)}>
        <.link navigate={~p"/admin/people/#{@guild["owner_id"]}"} class="font-mono hover:underline">
          {@guild["owner_id"]}
        </.link>
      </.data_field>
      <.data_field :if={@guild["vanity_code"] not in [nil, ""]} label={t(:guild_vanity)}>
        <span class="font-mono">{@guild["vanity_code"]}</span>
      </.data_field>
      <.data_field label={t(:guild_nsfw)}>{if @guild["nsfw"], do: t(:yes), else: t(:no)}</.data_field>
      <.data_field
        :for={{key, label} <- [{"icon", :guild_icon}, {"banner", :guild_banner_field}, {"splash", :guild_splash}, {"embed_splash", :guild_embed_splash}]}
        :if={@guild[key]}
        label={t(label)}
      >
        <.evidence_file file={@guild[key]} urls={@urls} label={t(label)} />
      </.data_field>
    </dl>
    """
  end

  defp kind_title(:message), do: t(:report_kind_message)
  defp kind_title(:user), do: t(:report_kind_user)
  defp kind_title(:guild), do: t(:report_kind_guild)

  defp guild_name(%{name: name}, _evidence), do: name
  defp guild_name(nil, evidence), do: get_in(evidence, ["guild", "name"])
end
