defmodule KitsulanWeb.Rpc.HomeService do
  @moduledoc "Вызовы `kitsulan.home.v1.HomeService` — главная инстанса (Ш5.4а)."

  use KitsulanWeb.Connect.Service, name: "kitsulan.home.v1.HomeService"

  alias Kitsulan.{Error, Home, Settings}
  alias Kitsulan.Home.V1
  alias Kitsulan.Page.V1, as: P
  alias KitsulanWeb.Rpc.Proto

  # Управление инстансом — по Connect, как `UpdateInstanceSettings` (Р113).
  rpc "UpdateInstanceHome", V1.UpdateInstanceHomeRequest, V1.UpdateInstanceHomeResponse,
    auth: :admin

  rpc "GetHomeLive", V1.GetHomeLiveRequest, V1.GetHomeLiveResponse
  rpc "JoinGuildFromHome", V1.JoinGuildFromHomeRequest, V1.JoinGuildFromHomeResponse

  # Офлайн-действие — мутация шлюза (Ш5.3г); повтор безвреден: слияние по максимуму.
  rpc "AckHome", V1.AckHomeRequest, V1.AckHomeResponse, limit: :none

  # Клиент спрашивает карточки снова, пока главная на экране.
  @refresh_after_ms 30_000

  def update_instance_home(%V1.UpdateInstanceHomeRequest{} = request, context) do
    page = request.page || %P.Page{}

    # Свой домен — из настроек адреса инстанса (`PHX_HOST`): с него встраивать нельзя (Р118).
    case Home.update(context.user.id, request.expected_version, page, KitsulanWeb.Endpoint.host()) do
      {:ok, version, page} ->
        {:ok, %V1.UpdateInstanceHomeResponse{version: version, page: page}}

      # Текущая страница — в `details`: клиент показывает «главную изменили».
      {:conflict, version, page} ->
        {:error,
         Error.new(:conflict, "главную уже изменили: версия #{version}",
           reason: :version_changed,
           params: %{version: version},
           details: [%V1.HomeState{version: version, page: page}]
         )}

      {:error, _} = error ->
        error
    end
  end

  def get_home_live(%V1.GetHomeLiveRequest{}, context) do
    cards =
      for card <- Home.live(context.user.id) do
        %V1.HomeCard{
          community: %P.CommunityRef{guild_id: card.guild.id},
          preview: %Kitsulan.Guild.V1.GuildPreview{
            guild: Proto.guild(card.guild),
            member_count: card.member_count,
            online_count: card.online_count
          },
          member: card.member,
          joinable: card.joinable
        }
      end

    {:ok, %V1.GetHomeLiveResponse{cards: cards, refresh_after_ms: @refresh_after_ms}}
  end

  def join_guild_from_home(%V1.JoinGuildFromHomeRequest{guild_id: guild_id}, context) do
    with {:ok, _guild} <- Home.join(context.user.id, guild_id) do
      {:ok, %V1.JoinGuildFromHomeResponse{guild_id: guild_id}}
    end
  end

  def ack_home(%V1.AckHomeRequest{} = request, context) do
    {:ok, marks} =
      Settings.ack_home(context.user.id, request.seen_version, request.dismiss_welcome)

    {:ok,
     %V1.AckHomeResponse{
       seen_version: marks.seen_version,
       welcome_dismissed: marks.welcome_dismissed
     }}
  end
end
