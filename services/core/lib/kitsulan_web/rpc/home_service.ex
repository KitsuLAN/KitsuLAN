defmodule KitsulanWeb.Rpc.HomeService do
  @moduledoc "Вызовы `kitsulan.home.v1.HomeService` — главная инстанса (Ш5.4а)."

  use KitsulanWeb.Connect.Service, name: "kitsulan.home.v1.HomeService"

  alias Kitsulan.{Error, Home, Settings}
  alias Kitsulan.Home.V1
  alias Kitsulan.Page.V1, as: P
  alias KitsulanWeb.Rpc.Proto

  alias Kitsulan.Guilds.{Directory, DirectoryPeers}

  rpc "ListDirectoryPeers", V1.ListDirectoryPeersRequest, V1.ListDirectoryPeersResponse,
    auth: :admin

  rpc "SetDirectoryPeer", V1.SetDirectoryPeerRequest, V1.SetDirectoryPeerResponse, auth: :admin
  rpc "ExchangeDirectory", V1.ExchangeDirectoryRequest, V1.ExchangeDirectoryResponse, auth: :none
  rpc "ListDirectory", V1.ListDirectoryRequest, V1.ListDirectoryResponse
  rpc "ListDirectoryChannels", V1.ListDirectoryChannelsRequest, V1.ListDirectoryChannelsResponse
  rpc "SubmitDirectory", V1.SubmitDirectoryRequest, V1.SubmitDirectoryResponse
  rpc "WithdrawDirectory", V1.WithdrawDirectoryRequest, V1.WithdrawDirectoryResponse
  rpc "ReviewDirectory", V1.ReviewDirectoryRequest, V1.ReviewDirectoryResponse, auth: :admin
  rpc "JoinDirectory", V1.JoinDirectoryRequest, V1.JoinDirectoryResponse

  # Управление инстансом — по Connect, как `UpdateInstanceSettings` (Р113).
  rpc "UpdateInstanceHome", V1.UpdateInstanceHomeRequest, V1.UpdateInstanceHomeResponse,
    auth: :admin

  rpc "GetHomeLive", V1.GetHomeLiveRequest, V1.GetHomeLiveResponse
  rpc "JoinGuildFromHome", V1.JoinGuildFromHomeRequest, V1.JoinGuildFromHomeResponse

  # Офлайн-действие — мутация шлюза (Ш5.3г); повтор безвреден: слияние по максимуму.
  rpc "AckHome", V1.AckHomeRequest, V1.AckHomeResponse, limit: :none

  # Клиент спрашивает карточки снова, пока главная на экране.
  @refresh_after_ms 30_000

  defp directory_access(:DIRECTORY_VIEW_PENDING, user),
    do: KitsulanWeb.Connect.authorize(:admin, user)

  defp directory_access(_, _), do: :ok

  def list_directory_peers(_, _), do: {:ok, DirectoryPeers.settings()}

  def set_directory_peer(r, ctx) do
    with {:ok, _} <- DirectoryPeers.configure(ctx.user.id, r),
         do: {:ok, %V1.SetDirectoryPeerResponse{}}
  end

  def exchange_directory(r, ctx), do: DirectoryPeers.exchange(r, ctx.remote_ip)

  defp channel(c, include_id) do
    %V1.DirectoryChannel{
      channel_id: if(include_id, do: c.id, else: 0),
      name: c.name,
      kind: Proto.channel_kind_proto(c.kind)
    }
  end

  def list_directory_channels(r, ctx) do
    with {:ok, channels} <- Directory.choices(ctx.user.id, r.guild_id) do
      {:ok, %V1.ListDirectoryChannelsResponse{channels: Enum.map(channels, &channel(&1, true))}}
    end
  end

  def list_directory(r, ctx) do
    with :ok <- directory_access(r.view, ctx.user),
         {:ok, rows, cursor} <- Directory.list(ctx.user, r) do
      cards =
        for {data, row} <- rows do
          data = if data.content_warning, do: data, else: %{data | warning_text: ""}
          owner = r.view == :DIRECTORY_VIEW_OWNED
          preview = if c = Map.get(data, :preview), do: channel(c, owner)

          unavailable =
            (owner or r.view == :DIRECTORY_VIEW_PENDING) and
              not is_nil(row && row.preview_channel_id) and is_nil(preview)

          card =
            struct!(
              V1.DirectoryCard,
              Map.merge(data, %{preview: preview, preview_unavailable: unavailable})
            )

          if row do
            status =
              Map.fetch!(
                %{
                  pending: :DIRECTORY_STATUS_PENDING,
                  approved: :DIRECTORY_STATUS_APPROVED,
                  rejected: :DIRECTORY_STATUS_REJECTED,
                  removed: :DIRECTORY_STATUS_REMOVED
                },
                row.status
              )

            details =
              struct!(
                V1.DirectoryDetails,
                Map.take(row, [:description, :language, :category, :tags, :share_with_partners])
              )

            %{
              card
              | status: status,
                version: row.version,
                details: details,
                joinable: card.joinable and row.status == :approved
            }
          else
            %{card | joinable: false}
          end
        end

      {:ok,
       %V1.ListDirectoryResponse{
         cards: cards,
         next_before_id: cursor,
         applications_paused: Directory.applications_paused?()
       }}
    end
  end

  def submit_directory(r, ctx) do
    choice =
      if p = r.preview,
        do: %{channel_id: p.channel_id, name: p.name, kind: Proto.channel_kind(p.kind)}

    with {:ok, _} <- Directory.command(ctx.user.id, :submit, %{r | preview: choice}),
         do: {:ok, %V1.SubmitDirectoryResponse{}}
  end

  def withdraw_directory(r, ctx) do
    with {:ok, _} <- Directory.command(ctx.user.id, :withdraw, r),
         do: {:ok, %V1.WithdrawDirectoryResponse{}}
  end

  def review_directory(r, ctx) do
    with {:ok, _} <- Directory.command(ctx.user.id, :review, r),
         do: {:ok, %V1.ReviewDirectoryResponse{}}
  end

  def join_directory(r, ctx) do
    with {:ok, _} <- Directory.command(ctx.user.id, :join, r),
         do: {:ok, %V1.JoinDirectoryResponse{}}
  end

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
