defmodule Kitsulan.Repo.Migrations.ManagedBotRoles do
  use Ecto.Migration

  def up do
    alter table(:roles) do
      add :bot_id, references(:users, type: :bigint)
    end

    create unique_index(:roles, [:guild_id, :bot_id], where: "bot_id IS NOT NULL")

    alter table(:application_bots) do
      add :requests_thread_send, :boolean, null: false, default: false
    end

    execute """
    CREATE OR REPLACE FUNCTION post_bot_message(p_channel bigint, p_candidate bigint, p_content text, p_bot bigint)
    RETURNS TABLE (message_id bigint, message_pts bigint)
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
    DECLARE v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
    BEGIN
      PERFORM 1 FROM application_bots b
        JOIN guild_bots i ON i.application_id = b.application_id
        LEFT JOIN roles r ON r.guild_id = i.guild_id AND r.bot_id = b.bot_id
        LEFT JOIN threads t ON t.id = p_channel AND t.guild_id = i.guild_id
        JOIN guild_channels c ON c.guild_id = i.guild_id AND c.id = coalesce(t.parent_id, p_channel)
        WHERE c.deleted_at IS NULL AND b.bot_id = p_bot AND b.token_hash IS NOT NULL
          AND ((t.id IS NULL AND c.kind IN (1,5) AND (i.send OR r.id IS NOT NULL))
            OR (r.id IS NOT NULL AND t.kind IN (1,3) AND t.deleted_at IS NULL
                AND NOT t.archived AND NOT t.locked AND c.kind IN (1,5,6,7)))
        FOR SHARE OF b, i;
      IF NOT FOUND THEN RETURN; END IF;
      SELECT issued.message_id, issued.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) issued;
      INSERT INTO messages(channel_id,id,author_id,content,nonce,mention_everyone,created_pts,kind,inserted_at)
        VALUES(p_channel,v_id,p_bot,p_content,0,false,v_pts,0,v_at);
      INSERT INTO channel_changes(channel_id,pts,op,message_ids,inserted_at)
        VALUES(p_channel,v_pts,1,ARRAY[v_id],v_at);
      RETURN QUERY SELECT v_id,v_pts;
    END $$
    """
  end

  def down do
    execute """
    CREATE OR REPLACE FUNCTION post_bot_message(p_channel bigint, p_candidate bigint, p_content text, p_bot bigint)
    RETURNS TABLE (message_id bigint, message_pts bigint)
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
    DECLARE v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
    BEGIN
      PERFORM 1 FROM application_bots b
        JOIN guild_bots i ON i.application_id = b.application_id
        JOIN guild_channels c ON c.guild_id = i.guild_id
        WHERE c.id = p_channel AND c.deleted_at IS NULL AND c.kind IN (1,5)
          AND b.bot_id = p_bot AND i.send AND b.token_hash IS NOT NULL
        FOR SHARE OF b, i;
      IF NOT FOUND THEN RETURN; END IF;
      SELECT issued.message_id, issued.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) issued;
      INSERT INTO messages(channel_id,id,author_id,content,nonce,mention_everyone,created_pts,kind,inserted_at)
        VALUES(p_channel,v_id,p_bot,p_content,0,false,v_pts,0,v_at);
      INSERT INTO channel_changes(channel_id,pts,op,message_ids,inserted_at)
        VALUES(p_channel,v_pts,1,ARRAY[v_id],v_at);
      RETURN QUERY SELECT v_id,v_pts;
    END $$
    """

    execute "DELETE FROM roles WHERE bot_id IS NOT NULL"

    execute "UPDATE guilds SET version = version + 1 WHERE id IN (SELECT guild_id FROM guild_bots)"

    alter table(:roles) do
      remove :bot_id
    end

    alter table(:application_bots) do
      remove :requests_thread_send
    end
  end
end
