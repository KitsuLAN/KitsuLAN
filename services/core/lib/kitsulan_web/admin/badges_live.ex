defmodule KitsulanWeb.Admin.BadgesLive do
  use KitsulanWeb, :admin_live
  alias Kitsulan.InstanceBadges, as: Badges

  @impl true
  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(page_title: t(:nav_badges), editing: nil)
     |> allow_upload(:icon, accept: ~w(.png .webp), max_entries: 1, max_file_size: 262_144)
     |> reload()}
  end

  defp reload(socket) do
    roles = for {guild, role, id} <- Badges.roles(), do: {"#{guild} · #{role}", id}
    assign(socket, badges: Badges.list(), roles: roles, rules: Badges.rules())
  end

  defp actor(socket), do: {:panel, socket.assigns.admin.id}

  def parse_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> id
      _ -> nil
    end
  end

  def parse_id(_), do: nil

  @impl true
  def handle_event("validate", _, socket), do: {:noreply, socket}

  def handle_event("cancel-upload", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :icon, ref)}

  def handle_event("edit", %{"id" => value}, socket) do
    badge = Enum.find(socket.assigns.badges, &(&1.id == parse_id(value)))
    {:noreply, reset_form(socket, badge)}
  end

  def handle_event("cancel", _, socket), do: {:noreply, reset_form(socket, nil)}

  def handle_event("save", fields, socket) do
    id = socket.assigns.editing && socket.assigns.editing.id
    upload = socket.assigns.uploads.icon

    if upload_errors(upload) != [] or
         Enum.any?(upload.entries, &(upload_errors(upload, &1) != [] or !&1.done?)) do
      finish(socket, {:error, :image})
    else
      image =
        consume_uploaded_entries(socket, :icon, fn %{path: path}, _ -> {:ok, File.read!(path)} end)
        |> List.first()

      result = Badges.save(actor(socket), id, fields, image)

      if match?({:ok, _}, result) do
        {:noreply,
         socket |> put_flash(:info, t(:badge_saved)) |> push_navigate(to: ~p"/admin/badges")}
      else
        finish(socket, result)
      end
    end
  end

  def handle_event("delete", %{"id" => value}, socket) do
    id = parse_id(value)
    result = Badges.delete(actor(socket), id)

    socket =
      if socket.assigns.editing && socket.assigns.editing.id == id,
        do: reset_form(socket, nil),
        else: socket

    finish(socket, result)
  end

  def handle_event(action, %{"badge_id" => value, "role" => role}, socket)
      when action in ["bind", "unbind"] do
    case {parse_id(value), parse_id(role)} do
      {id, r} when is_integer(id) and is_integer(r) ->
        finish(socket, Badges.rule(actor(socket), id, r, action == "bind"))

      _ ->
        finish(socket, {:error, :missing})
    end
  end

  defp reset_form(socket, badge) do
    Enum.reduce(socket.assigns.uploads.icon.entries, socket, &cancel_upload(&2, :icon, &1.ref))
    |> assign(editing: badge)
  end

  defp finish(socket, {:ok, _}),
    do: {:noreply, socket |> reload() |> put_flash(:info, t(:badge_saved))}

  defp finish(socket, {:error, reason}) do
    key =
      case reason do
        :image -> :badge_invalid
        :text -> :badge_text
        _ -> :badge_missing
      end

    {:noreply, put_flash(socket, :error, t(key))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:badges} flash={@flash}>
      <.page_header title={t(:nav_badges)} description={t(:badges_intro)} />
      <div class="flex flex-col gap-4">
        <.section_card id="badge-editor" title={if @editing, do: t(:badge_edit), else: t(:badge_new)}>
          <form id={"badge-form-#{if @editing, do: @editing.id, else: "new"}"} phx-submit="save" phx-change="validate" class="flex flex-col gap-3">
            <.form_field label={t(:badge_name)} name="name" value={@editing && @editing.name} required maxlength="64" />
            <.form_field label={t(:badge_description)} name="description" value={@editing && @editing.description} maxlength="256" />
            <label class="text-sm text-neutral-700">
              {t(:badge_image)}
              <.live_file_input upload={@uploads.icon} class="block mt-2" />
            </label>
            <p :if={upload_errors(@uploads.icon) != []} class="text-sm text-red-700">{t(:badge_invalid)}</p>
            <div :for={entry <- @uploads.icon.entries} class="flex items-center gap-2">
              <span>{entry.client_name}</span>
              <span :if={upload_errors(@uploads.icon, entry) != []} class="text-sm text-red-700">{t(:badge_invalid)}</span>
              <.button phx-click="cancel-upload" phx-value-ref={entry.ref}>{t(:badge_remove_file)}</.button>
            </div>
            <div>
              <.button type="submit" variant={:primary}>{t(:badge_save)}</.button>
              <.button :if={@editing} phx-click="cancel">{t(:badge_cancel)}</.button>
            </div>
          </form>
        </.section_card>
        <.section_card :for={badge <- @badges} id={"badge-#{badge.id}"} title={badge.name} description={badge.description}>
          <:actions>
            <.button phx-click="edit" phx-value-id={badge.id}>{t(:badge_edit)}</.button>
            <.button variant={:danger} phx-click="delete" phx-value-id={badge.id} data-confirm={t(:badge_delete_confirm)}>{t(:badge_delete)}</.button>
          </:actions>
          <div class="flex gap-4 items-start">
            <img class="h-12 w-12 object-contain" src={~p"/instance-badges/#{badge.image_key}"} alt={badge.name} />
            <div class="flex flex-col gap-2 min-w-0">
              <div :for={{guild,role,id} <- Map.get(@rules,badge.id,[])} class="flex items-center gap-2 text-sm">
                <span>{guild} · {role}</span>
                <.button phx-click="unbind" phx-value-badge_id={badge.id} phx-value-role={id}>{t(:badge_unbind)}</.button>
              </div>
              <form :if={@roles != []} id={"rule-#{badge.id}"} phx-submit="bind" class="flex flex-wrap gap-2 items-end">
                <input type="hidden" name="badge_id" value={badge.id} />
                <.form_field type="select" name="role" label={t(:badge_role)} options={[{t(:badge_pick),""} | @roles]} required />
                <.button type="submit">{t(:badge_bind)}</.button>
              </form>
            </div>
          </div>
        </.section_card>
      </div>
    </Layouts.app>
    """
  end
end
