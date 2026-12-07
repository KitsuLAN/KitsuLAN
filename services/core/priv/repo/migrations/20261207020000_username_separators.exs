defmodule Kitsulan.Repo.Migrations.UsernameSeparators do
  use Ecto.Migration

  # Имя пользователя (Р370, уточнение Р30): `.` и `_` — только между буквами и цифрами, поэтому имени из
  # одних разделителей не бывает. Прежний CHECK пускал любые `a–z 0–9 . _` длиной 2–32 — и «____», и «.a»
  # (правило точки знало только ядро). Теперь база проверяет правило целиком, как ядро
  # (`Kitsulan.Identity.Username`).
  #
  # Уже заведённые имена, которые правило запрещает, становятся `user<id>`: человек выберет новое в
  # настройках. Удалённые учётные записи (`deleted-<id>`) не трогаются. Если `user<id>` кто-то уже занял,
  # строка не переименуется и CHECK не встанет — миграция остановится, переименуйте вручную.
  #
  # Обновление кластера по одной копии (Р354): прежняя копия ядра, пустив запрещённое имя, получит отказ
  # базы — только в окне обновления.
  @rule "username ~ '^[a-z0-9]+([._][a-z0-9]+)*$' AND char_length(username) BETWEEN 2 AND 32"
  @deleted "username ~ '^deleted-[0-9]+$'"

  def up do
    execute """
    UPDATE users SET username = 'user' || id, updated_at = now()
    WHERE NOT (#{@rule}) AND NOT (#{@deleted})
      AND NOT EXISTS (SELECT 1 FROM users taken WHERE taken.username = 'user' || users.id)
    """

    execute "ALTER TABLE users DROP CONSTRAINT username_form"
    execute "ALTER TABLE users ADD CONSTRAINT username_form CHECK ((#{@rule}) OR #{@deleted})"
  end

  def down do
    execute "ALTER TABLE users DROP CONSTRAINT username_form"

    execute "ALTER TABLE users ADD CONSTRAINT username_form " <>
              "CHECK (username ~ '^[a-z0-9._]{2,32}$' OR username ~ '^deleted-[0-9]+$')"
  end
end
