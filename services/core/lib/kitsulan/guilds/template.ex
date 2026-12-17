defmodule Kitsulan.Guilds.Template do
  @moduledoc """
  Разовый импорт (Р377). Ссылки — номера внутри запроса, 0 означает @everyone
  у роли и отсутствие ссылки у канала. Проверяем весь план до обращения к хранилищу.
  """
  alias Kitsulan.{Error, Repo, Snowflake, Voice}

  alias Kitsulan.Guilds.{
    Channel,
    ChannelNames,
    Commands,
    Forum,
    Guild,
    Overwrite,
    Permissions,
    Role,
    Verification
  }

  def plan(t) do
    cond do
      length(t.roles) >= 250 ->
        invalid("roles", "не больше 250 ролей вместе с @everyone")

      length(t.channels) > 500 ->
        invalid("channels", "не больше 500 каналов")

      t.verification_level not in Verification.levels() ->
        invalid("verification_level", "неизвестный уровень проверки")

      t.default_notification_level not in [:inherit, :all, :mentions, :none] ->
        invalid("default_notification_level", "неизвестный уровень уведомлений")

      t.explicit_content_filter not in 0..2 ->
        invalid("explicit_content_filter", "неизвестный фильтр")

      t.afk_timeout_s not in 60..3600 ->
        invalid("afk_timeout_s", "от 60 до 3600 секунд")

      true ->
        prepare(t)
    end
  end

  defp prepare(t) do
    kinds = t.channels |> Enum.with_index(1) |> Map.new(fn {c, i} -> {i, c.kind} end)
    count = length(t.roles)

    cond do
      t.system_channel != 0 and kinds[t.system_channel] not in [:text, :news] ->
        invalid("system_channel", "нужен текстовый или новостной канал")

      t.afk_channel != 0 and kinds[t.afk_channel] != :voice ->
        invalid("afk_channel", "нужен голосовой канал")

      true ->
        with {:ok, roles} <- check_items(t.roles, "roles", &role/3),
             {:ok, channels} <-
               check_items(t.channels, "channels", &channel(&1, &2, &3, kinds, count)) do
          settings =
            Map.take(t, [
              :verification_level,
              :default_notification_level,
              :explicit_content_filter,
              :afk_timeout_s,
              :suppress_join_notices
            ])

          {:ok,
           %{
             settings: settings,
             roles: roles,
             channels: channels,
             system_channel: t.system_channel,
             afk_channel: t.afk_channel,
             everyone_permissions:
               Bitwise.bor(
                 Permissions.known(t.everyone_permissions || Permissions.default_everyone()),
                 Permissions.mask([:change_profile, :use_entrance_sounds])
               )
           }}
        end
    end
  end

  defp check_items(items, key, check) do
    items
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {item, i}, {:ok, acc} ->
      field = "template.#{key}[#{i}]"

      with {:ok, name} <- Commands.check_name(item.name, field <> ".name", 100),
           {:ok, checked} <- check.(%{item | name: name}, i + 1, field) do
        {:cont, {:ok, [checked | acc]}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      error -> error
    end
  end

  defp role(r, position, field) do
    cond do
      r.color > 0xFFFFFF ->
        {:error, Error.invalid(field <> ".color", "цвет RGB вне диапазона")}

      r.name == "@everyone" ->
        {:error, Error.invalid(field <> ".name", "служебная роль")}

      true ->
        {:ok, Map.merge(r, %{position: position, permissions: Permissions.known(r.permissions)})}
    end
  end

  defp channel(c, index, field, kinds, count) do
    targets = Enum.map(c.overwrites, & &1.role)
    archive = Map.get(c, :default_auto_archive_minutes, 0)
    slowmode = Map.get(c, :default_thread_slowmode_ms, 0)

    cond do
      c.kind not in [:text, :news, :category, :voice, :forum, :media, :link, :stage, :broadcast] ->
        {:error, Error.invalid(field <> ".kind", "неизвестный вид канала")}

      c.parent != 0 and (c.kind == :category or kinds[c.parent] != :category) ->
        {:error, Error.invalid(field <> ".parent", "нужна корневая категория")}

      length(targets) > count + 1 or Enum.any?(targets, &(&1 > count)) or
          Enum.uniq(targets) != targets ->
        {:error, Error.invalid(field <> ".overwrites", "неизвестная или повторная роль")}

      c.kind == :link and c.slowmode_ms != 0 ->
        {:error, Error.invalid(field <> ".slowmode_ms", "у ссылки нет чата")}

      c.slowmode_ms > 21_600_000 ->
        {:error, Error.invalid(field <> ".slowmode_ms", "не больше 6 часов")}

      (archive != 0 or slowmode != 0) and c.kind not in [:text, :news, :forum, :media] ->
        {:error, Error.invalid(field, "канал не поддерживает ветки")}

      error = Kitsulan.Guilds.Channel.thread_defaults_error(archive, slowmode) ->
        {:error, error}

      true ->
        bitrate =
          if c.kind in [:voice, :stage, :broadcast] and c.bitrate > 0,
            do: c.bitrate |> max(Voice.min_bitrate()) |> min(Channel.max_bitrate(c.kind)),
            else: 0

        with {:ok, url} <- Channel.link_url(c.kind, c[:url], field <> ".url"),
             {:ok, forum} <- Forum.apply_settings(c.kind, nil, Map.get(c, :forum), %{}) do
          {:ok,
           Map.merge(c, %{
             forum: forum,
             url: url,
             index: index,
             name: ChannelNames.fit(%Guild{}, c.kind, c.name),
             topic: String.slice(c.topic, 0, Forum.topic_limit(c.kind)),
             bitrate: bitrate,
             user_limit:
               if(c.kind in [:voice, :stage, :broadcast],
                 do: min(c.user_limit, Channel.max_users(c.kind)),
                 else: 0
               )
           })}
        end
    end
  end

  defp invalid(field, message), do: {:error, Error.invalid("template." <> field, message)}

  def insert_roles(guild_id, plan) do
    Repo.insert!(%Role{
      id: guild_id,
      guild_id: guild_id,
      name: "@everyone",
      permissions: plan.everyone_permissions
    })

    Enum.reduce(plan.roles, %{0 => guild_id}, fn attrs, ids ->
      id = Snowflake.next_id()
      Repo.insert!(struct!(%Role{id: id, guild_id: guild_id}, attrs))
      Map.put(ids, attrs.position, id)
    end)
  end

  def insert_overwrites(_, [], _), do: :ok

  def insert_overwrites(channel_id, overwrites, roles) do
    rows =
      Enum.map(overwrites, fn o ->
        %{
          channel_id: channel_id,
          target: :role,
          target_id: Map.fetch!(roles, o.role),
          allow: Permissions.known(o.allow),
          deny: Permissions.known(o.deny)
        }
      end)

    Repo.insert_all(Overwrite, rows)
  end
end
