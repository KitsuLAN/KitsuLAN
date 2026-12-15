defmodule KitsulanWeb.Rpc.LinkService do
  @moduledoc """
  Вызовы `kitsulan.link.v1.LinkService`: короткие ссылки `/s/<код>` (Р340, `Kitsulan.ShortLinks`)
  и публичные снимки CSS (Р396, `Kitsulan.SharedThemes`, до 20 публикаций в минуту на узел).

  Пределы: создание — ведро человека, 30 в час, подряд до 10 (`Limits.short_links/1`), поверх общего
  ведра изменяющих команд; разворачивание — 120 в минуту на человека (`short_link_resolve`).
  """

  use KitsulanWeb.Connect.Service, name: "kitsulan.link.v1.LinkService"

  alias Kitsulan.{SharedThemes, ShortLinks}
  alias Kitsulan.Link.V1, as: V1
  alias KitsulanWeb.Rpc.{Limits, Proto}

  rpc "CreateShortLink", V1.CreateShortLinkRequest, V1.CreateShortLinkResponse
  rpc "ResolveShortLink", V1.ResolveShortLinkRequest, V1.ResolveShortLinkResponse, limit: :none
  rpc "ListShortLinks", V1.ListShortLinksRequest, V1.ListShortLinksResponse
  rpc "DeleteShortLink", V1.DeleteShortLinkRequest, V1.DeleteShortLinkResponse

  rpc "ShareTheme", V1.ShareThemeRequest, V1.ShareThemeResponse
  rpc "ListSharedThemes", V1.ListSharedThemesRequest, V1.ListSharedThemesResponse
  rpc "RevokeSharedTheme", V1.RevokeSharedThemeRequest, V1.RevokeSharedThemeResponse

  def share_theme(%V1.ShareThemeRequest{css: css}, ctx) do
    with :ok <- Limits.check(:share_theme, ctx.remote_ip, Integer.to_string(ctx.user.id)),
         {:ok, theme} <- SharedThemes.publish(ctx.user.id, css) do
      {:ok, %V1.ShareThemeResponse{theme: struct!(V1.SharedTheme, theme)}}
    end
  end

  def list_shared_themes(_, ctx) do
    themes = Enum.map(SharedThemes.list(ctx.user.id), &struct!(V1.SharedTheme, &1))
    {:ok, %V1.ListSharedThemesResponse{themes: themes}}
  end

  def revoke_shared_theme(%V1.RevokeSharedThemeRequest{code: code}, ctx) do
    SharedThemes.revoke(ctx.user.id, code)
    {:ok, %V1.RevokeSharedThemeResponse{}}
  end

  def create_short_link(%V1.CreateShortLinkRequest{target: target}, ctx) do
    # Проверка цели — до ведра: опечатка в адресе не тратит попытку.
    with {:ok, _external, _target} <- ShortLinks.check_target(target),
         :ok <- Limits.short_links(ctx.user.id),
         {:ok, link, created} <- ShortLinks.create(ctx.user.id, target) do
      {:ok, %V1.CreateShortLinkResponse{link: Proto.short_link(link), created: created}}
    end
  end

  def resolve_short_link(%V1.ResolveShortLinkRequest{code: code}, ctx) do
    with :ok <- Limits.check(:short_link_resolve, ctx.remote_ip, Integer.to_string(ctx.user.id)),
         {:ok, link} <- ShortLinks.resolve(code) do
      {:ok, %V1.ResolveShortLinkResponse{link: Proto.short_link(link)}}
    end
  end

  def list_short_links(%V1.ListShortLinksRequest{}, ctx) do
    links = ctx.user.id |> ShortLinks.list() |> Enum.map(&Proto.short_link/1)
    {:ok, %V1.ListShortLinksResponse{links: links}}
  end

  def delete_short_link(%V1.DeleteShortLinkRequest{code: code}, ctx) do
    :ok = ShortLinks.delete(ctx.user.id, code)
    {:ok, %V1.DeleteShortLinkResponse{}}
  end
end
