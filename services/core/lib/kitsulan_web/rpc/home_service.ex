defmodule KitsulanWeb.Rpc.HomeService do
  @moduledoc "Вызовы `kitsulan.home.v1.HomeService` — главная инстанса (Ш5.4а)."

  use KitsulanWeb.Connect.Service, name: "kitsulan.home.v1.HomeService"

  alias Kitsulan.{Error, Home}
  alias Kitsulan.Home.V1

  # Управление инстансом — по Connect, как `UpdateInstanceSettings` (Р113).
  rpc "UpdateInstanceHome", V1.UpdateInstanceHomeRequest, V1.UpdateInstanceHomeResponse,
    auth: :admin

  def update_instance_home(%V1.UpdateInstanceHomeRequest{} = request, context) do
    case Home.update(context.user.id, request.expected_version, request.page || %V1.HomePage{}) do
      {:ok, version, page} ->
        {:ok, %V1.UpdateInstanceHomeResponse{version: version, page: page}}

      # Текущая страница — в `details`: клиент показывает «главную изменили».
      {:conflict, version, page} ->
        {:error,
         Error.new(:conflict, "главную уже изменили: версия #{version}",
           details: [%V1.HomeState{version: version, page: page}]
         )}

      {:error, _} = error ->
        error
    end
  end
end
