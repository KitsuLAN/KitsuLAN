defmodule KitsulanWeb.Rpc.ReleaseService do
  @moduledoc "Вызовы `kitsulan.release.v1.ReleaseService` — релизы сообщества (Р307)."

  use KitsulanWeb.Connect.Service, name: "kitsulan.release.v1.ReleaseService"

  alias Kitsulan.{Messages, Releases}
  alias Kitsulan.Release.V1, as: V1
  alias KitsulanWeb.Rpc.Proto

  rpc "RequestReleaseUpload", V1.RequestReleaseUploadRequest, V1.RequestReleaseUploadResponse
  rpc "PublishRelease", V1.PublishReleaseRequest, V1.PublishReleaseResponse, limit: :messages
  rpc "WithdrawRelease", V1.WithdrawReleaseRequest, V1.WithdrawReleaseResponse
  rpc "GetReleaseSources", V1.GetReleaseSourcesRequest, V1.GetReleaseSourcesResponse
  rpc "SetReleaseSources", V1.SetReleaseSourcesRequest, V1.SetReleaseSourcesResponse

  def request_release_upload(%V1.RequestReleaseUploadRequest{} = r, ctx) do
    with {:ok, up} <- Releases.upload(ctx.user, r.channel_id, r.size_bytes, r.check_hashes) do
      {:ok,
       %V1.RequestReleaseUploadResponse{
         upload_url: up.url,
         passport: up.passport,
         presence: up.presence,
         batch_limit: up.batch_limit,
         max_bytes: up.max_bytes,
         expires_at_ms: up.expires_at * 1000
       }}
    end
  end

  def publish_release(%V1.PublishReleaseRequest{} = r, ctx) do
    attrs = %{
      name: r.name,
      version: r.version,
      notes: r.notes,
      files: for(f <- r.files, do: %{path: f.path, blake3: f.blake3})
    }

    with {:ok, %{message: message, pts: pts}} <- Releases.publish(ctx.user, r.channel_id, attrs),
         {:ok, guild_id} <- Messages.route(r.channel_id) do
      {:ok,
       %V1.PublishReleaseResponse{
         message: Proto.message(message, guild_id, ctx.user.id, %{}),
         pts: pts
       }}
    end
  end

  def get_release_sources(%V1.GetReleaseSourcesRequest{} = r, ctx) do
    with {:ok, sources} <- Releases.sources(ctx.user, r.channel_id) do
      {:ok, %V1.GetReleaseSourcesResponse{instance: sources.instance, mirrors: sources.mirrors}}
    end
  end

  def set_release_sources(%V1.SetReleaseSourcesRequest{} = r, ctx) do
    with {:ok, mirrors} <- Releases.set_sources(ctx.user, r.channel_id, r.mirrors) do
      {:ok, %V1.SetReleaseSourcesResponse{mirrors: mirrors}}
    end
  end

  def withdraw_release(%V1.WithdrawReleaseRequest{} = r, ctx) do
    with {:ok, pts} <- Releases.withdraw(ctx.user, r.channel_id, r.name) do
      {:ok, %V1.WithdrawReleaseResponse{pts: pts}}
    end
  end
end
