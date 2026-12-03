defmodule KitsulanWeb.Rpc.LinkService do
  @moduledoc """
  Вызовы `kitsulan.link.v1.LinkService`: короткие ссылки `/s/<код>` (Р340, `Kitsulan.ShortLinks`).

  Пределы: создание — ведро человека, 30 в час, подряд до 10 (`Limits.short_links/1`), поверх общего
  ведра изменяющих команд; разворачивание — 120 в минуту на человека (`short_link_resolve`).
  """

  use KitsulanWeb.Connect.Service, name: "kitsulan.link.v1.LinkService"

  alias Kitsulan.ShortLinks
  alias Kitsulan.Link.V1, as: V1
  alias KitsulanWeb.Rpc.{Limits, Proto}

  rpc "CreateShortLink", V1.CreateShortLinkRequest, V1.CreateShortLinkResponse
  rpc "ResolveShortLink", V1.ResolveShortLinkRequest, V1.ResolveShortLinkResponse, limit: :none
  rpc "ListShortLinks", V1.ListShortLinksRequest, V1.ListShortLinksResponse
  rpc "DeleteShortLink", V1.DeleteShortLinkRequest, V1.DeleteShortLinkResponse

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
