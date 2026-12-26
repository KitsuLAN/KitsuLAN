defmodule Kitsulan.Settings.AccountFields do
  @moduledoc """
  Поля настроек аккаунта (settings.v1.UserSettings, кроме блока настроек
  клиента) и их хранение. В ядре — `%{поле => {значение, время}}`, в базе —
  jsonb `{"поле": [значение, время]}`. Время — `issued_at_ms` действия,
  изменившего поле последним (Р23): по нему изменения с разных устройств
  сливаются по полям. Нет поля — умолчание клиента: ядро умолчаний не знает.

  Значения: перечисления — атомы (`:default` — UNSPECIFIED), папка гильдий —
  `%{folder_id, name, color, icon, icon_when_collapsed, guild_ids}`, домены —
  список строк, статус-текст — `t:Kitsulan.Settings.CustomStatus.t/0` или `nil`
  (убран). Незнакомое из базы пропускается: поле могли убрать из контракта.
  """

  use Ecto.Type

  alias Kitsulan.Error
  @audiences [1, 2, 3, 4, 8, 16]
  @calls @audiences ++ [33, 34, 35, 36, 40]
  alias Kitsulan.Settings.CustomStatus

  @statuses [:default, :online, :idle, :do_not_disturb, :invisible]

  @fields %{
    nsfw_display: {:enum, [:default, :show, :warn, :hide]},
    status: {:enum, @statuses},
    status_resets_at_ms: :time,
    status_resets_to: {:enum, @statuses},
    locale: :string,
    regional_format: :string,
    time_format: {:enum, [:default, :twelve_hour, :twenty_four_hour]},
    timestamp_format: {:enum, [:default, :iso_8601, :day_month_year, :month_day_year]},
    theme: :string,
    developer_mode: :boolean,
    message_display_compact: :boolean,
    profile_privacy: :profile_privacy,
    default_share_voice_activity: :boolean,
    friend_source_flags: :friend_sources,
    incoming_call_flags: :incoming_calls,
    group_dm_add_permission_flags: :group_add,
    friend_dm_filter: {:enum, [:default, :show, :blur, :block]},
    non_friend_dm_filter: {:enum, [:default, :show, :blur, :block]},
    default_guilds_restricted: :boolean,
    restricted_guilds: :guild_ids,
    bot_restricted_guilds: :guild_ids,
    bot_default_guilds_restricted: :boolean,
    inline_attachment_media: :boolean,
    inline_embed_media: :boolean,
    render_embeds: :boolean,
    render_reactions: :boolean,
    render_spoilers: {:enum, [:default, :always, :on_click, :if_moderator]},
    gif_auto_play: :boolean,
    animate_emoji: :boolean,
    animate_stickers: {:enum, [:default, :always, :on_interaction, :never]},
    default_hide_muted_channels: :boolean,
    afk_timeout_ms: :time,
    guild_folders: :guild_folders,
    trusted_domains: :domains,
    custom_status: :custom_status,
    # Отметки главной (Ш5.4а, Р115): пишет только `Kitsulan.Settings.ack_home/3`
    # своим слиянием, в `SetUserSettings` их нет.
    home_seen_version: :version,
    home_welcome_dismissed: :boolean
  }

  @home_marks [:home_seen_version, :home_welcome_dismissed]

  # Пределы — в комментариях settings.proto.
  @max_string_bytes 64
  @max_folders 100
  @max_folder_guilds 200
  @max_folder_name 100
  @max_icon_bytes 32
  @max_color 0xFFFFFF
  @max_domains 1000
  @max_domain_bytes 253

  @type t :: %{optional(atom()) => {term(), integer()}}

  @doc "Имена полей."
  @spec names() :: [atom()]
  def names, do: Map.keys(@fields)

  @doc "Поля, которые меняет `SetUserSettings`: все, кроме отметок главной."
  @spec settable_names() :: [atom()]
  def settable_names, do: names() -- @home_marks

  @doc "Значения без времени."
  @spec values(t()) :: %{optional(atom()) => term()}
  def values(fields), do: Map.new(fields, fn {name, {value, _at}} -> {name, value} end)

  @doc "Проверить значения изменения `%{поле => значение}`; незнакомое поле — ошибка."
  @spec validate(map()) :: :ok | {:error, Error.t()}
  def validate(changes) do
    Enum.reduce_while(changes, :ok, fn {name, value}, :ok ->
      case check(Map.get(@fields, name), name, value) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp check(nil, name, _value),
    do: {:error, Error.invalid(to_string(name), "нет такой настройки")}

  defp check({:enum, allowed}, name, value) do
    if value in allowed, do: :ok, else: invalid(name, "неизвестное значение")
  end

  defp check(:incoming_calls, _, flags) when flags in @calls, do: :ok
  defp check(:group_add, _, flags) when flags in @audiences, do: :ok
  defp check(:profile_privacy, _, level) when level in 0..2, do: :ok
  defp check(:friend_sources, _name, flags) when flags in 0..7, do: :ok

  defp check(:guild_ids, name, ids) when is_list(ids) do
    if length(ids) <= 1000 and Enum.all?(ids, &(&1 in 1..9_223_372_036_854_775_807)) and
         Enum.uniq(ids) == ids,
       do: :ok,
       else: invalid(name, "ожидается до 1000 разных идентификаторов сообществ")
  end

  defp check(:boolean, _name, value) when is_boolean(value), do: :ok
  defp check(:time, _name, value) when is_integer(value) and value >= 0, do: :ok
  defp check(:version, _name, value) when is_integer(value) and value >= 0, do: :ok

  defp check(:time, name, value) when is_integer(value),
    do: invalid(name, "не может быть отрицательным")

  defp check(:string, name, value), do: check_string(name, value, @max_string_bytes)

  defp check(:domains, name, domains) when is_list(domains) do
    cond do
      length(domains) > @max_domains ->
        too_many(name, "доменов больше #{@max_domains}", :too_many, %{max: @max_domains})

      Enum.any?(domains, &(&1 == "")) ->
        invalid(name, "пустой домен")

      true ->
        Enum.reduce_while(domains, :ok, fn domain, :ok ->
          case check_string(name, domain, @max_domain_bytes) do
            :ok -> {:cont, :ok}
            error -> {:halt, error}
          end
        end)
    end
  end

  defp check(:guild_folders, name, folders) when is_list(folders) do
    guilds = folders |> Enum.map(&length(&1.guild_ids)) |> Enum.sum()

    cond do
      length(folders) > @max_folders ->
        too_many(name, "папок больше #{@max_folders}", :too_many, %{max: @max_folders})

      guilds > @max_folder_guilds ->
        too_many(name, "гильдий в папках больше #{@max_folder_guilds}", :too_many, %{
          max: @max_folder_guilds
        })

      true ->
        Enum.reduce_while(folders, :ok, fn folder, :ok ->
          case check_folder(name, folder) do
            :ok -> {:cont, :ok}
            error -> {:halt, error}
          end
        end)
    end
  end

  defp check(:custom_status, name, value) do
    case CustomStatus.check(value) do
      :ok ->
        :ok

      {:invalid, description} ->
        invalid(name, description)

      {:limit, description, max} ->
        too_many(name, description, :too_long, %{max: max, unit: :chars})
    end
  end

  defp check(_type, name, _value), do: invalid(name, "значение не того вида")

  defp check_folder(name, folder) do
    cond do
      folder.folder_id < -1 ->
        invalid(name, "номер папки меньше -1")

      folder.color != nil and folder.color > @max_color ->
        invalid(name, "цвет — не RGB")

      not String.valid?(folder.name) ->
        invalid(name, "имя папки — не UTF-8")

      String.length(folder.name) > @max_folder_name ->
        too_many(name, "имя папки длиннее #{@max_folder_name}", :too_long, %{
          max: @max_folder_name,
          unit: :chars
        })

      true ->
        check_string(name, folder.icon, @max_icon_bytes)
    end
  end

  defp check_string(name, value, max) do
    cond do
      not is_binary(value) or not String.valid?(value) ->
        invalid(name, "строка — не UTF-8")

      byte_size(value) > max ->
        too_many(name, "длиннее #{max} байт", :too_long, %{max: max, unit: :bytes})

      true ->
        :ok
    end
  end

  defp invalid(name, description), do: {:error, Error.invalid(to_string(name), description)}

  # Предел настройки: ошибка — «настройки больше предела», нарушение — у поля, со своей причиной.
  defp too_many(name, description, field_reason, params) do
    {:error,
     Error.new(:limit_exceeded, description,
       reason: :settings_too_large,
       params: params,
       field_violations: [
         Error.violation(to_string(name), description, reason: field_reason, params: params)
       ]
     )}
  end

  # --- Ecto.Type ---

  @impl true
  def type, do: :map

  @impl true
  def cast(fields) when is_map(fields), do: {:ok, fields}
  def cast(_), do: :error

  @impl true
  def dump(fields) when is_map(fields) do
    {:ok,
     Map.new(fields, fn {name, {value, at}} ->
       {Atom.to_string(name), [encode(Map.fetch!(@fields, name), value), at]}
     end)}
  end

  def dump(_), do: :error

  @impl true
  def load(json) when is_map(json) do
    {:ok,
     Enum.reduce(@fields, %{}, fn {name, type}, acc ->
       with [raw, at] when is_integer(at) <- Map.get(json, Atom.to_string(name)),
            {:ok, value} <- decode(type, raw) do
         Map.put(acc, name, {value, at})
       else
         _ -> acc
       end
     end)}
  end

  def load(_), do: :error

  defp encode({:enum, _}, value), do: Atom.to_string(value)

  defp encode(:guild_folders, folders) do
    Enum.map(folders, fn folder ->
      folder |> Map.take(folder_keys()) |> Map.new(fn {k, v} -> {Atom.to_string(k), v} end)
    end)
  end

  defp encode(:custom_status, nil), do: nil

  defp encode(:custom_status, status),
    do: %{"text" => status.text, "emoji" => status.emoji, "expires_at_ms" => status.expires_at_ms}

  defp encode(_type, value), do: value

  defp decode({:enum, allowed}, raw) when is_binary(raw) do
    case Enum.find(allowed, &(Atom.to_string(&1) == raw)) do
      nil -> :error
      value -> {:ok, value}
    end
  end

  defp decode(:incoming_calls, raw) when raw in @calls, do: {:ok, raw}
  defp decode(:group_add, raw) when raw in @audiences, do: {:ok, raw}
  defp decode(:profile_privacy, level) when level in 0..2, do: {:ok, level}
  defp decode(:friend_sources, raw) when raw in 0..7, do: {:ok, raw}
  defp decode(:guild_ids, ids) when is_list(ids), do: {:ok, ids}
  defp decode(:boolean, raw) when is_boolean(raw), do: {:ok, raw}
  defp decode(:time, raw) when is_integer(raw), do: {:ok, raw}
  defp decode(:version, raw) when is_integer(raw) and raw >= 0, do: {:ok, raw}
  defp decode(:string, raw) when is_binary(raw), do: {:ok, raw}

  defp decode(:domains, raw) when is_list(raw) do
    if Enum.all?(raw, &is_binary/1), do: {:ok, raw}, else: :error
  end

  defp decode(:guild_folders, raw) when is_list(raw) do
    folders = Enum.map(raw, &decode_folder/1)
    if Enum.all?(folders, &is_map/1), do: {:ok, folders}, else: :error
  end

  defp decode(:custom_status, nil), do: {:ok, nil}

  defp decode(:custom_status, %{"text" => text, "emoji" => emoji, "expires_at_ms" => expires})
       when is_binary(text) and is_binary(emoji) and is_integer(expires),
       do: {:ok, %{text: text, emoji: emoji, expires_at_ms: expires}}

  defp decode(_type, _raw), do: :error

  defp decode_folder(%{
         "folder_id" => folder_id,
         "name" => name,
         "color" => color,
         "icon" => icon,
         "icon_when_collapsed" => collapsed,
         "guild_ids" => guild_ids
       })
       when is_integer(folder_id) and is_binary(name) and (is_integer(color) or is_nil(color)) and
              is_binary(icon) and is_boolean(collapsed) and is_list(guild_ids) do
    %{
      folder_id: folder_id,
      name: name,
      color: color,
      icon: icon,
      icon_when_collapsed: collapsed,
      guild_ids: guild_ids
    }
  end

  defp decode_folder(_raw), do: nil

  defp folder_keys, do: [:folder_id, :name, :color, :icon, :icon_when_collapsed, :guild_ids]
end
