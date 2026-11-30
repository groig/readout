defmodule Readout.Repo.Migrations.AddWorkspaces do
  use Ecto.Migration

  @default_id "00000000-0000-4000-8000-000000000001"
  @workspace_tables ~w(documents rooms room_documents links notifications document_subscriptions audit_events invitations)a

  def up do
    create table(:workspaces, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :string, null: false
      add :slug, :string, null: false
      add :archived_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    create unique_index(:workspaces, [:slug])

    create table(:memberships, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false

      add :workspace_id, references(:workspaces, type: :binary_id, on_delete: :restrict),
        null: false

      add :role, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:memberships, [:user_id, :workspace_id])
    create index(:memberships, [:workspace_id, :role])

    create constraint(:memberships, :membership_role_must_be_valid,
             check: "role IN ('admin', 'member', 'observer')"
           )

    execute """
    INSERT INTO workspaces (id, name, slug, inserted_at, updated_at)
    SELECT '#{@default_id}', COALESCE((SELECT name FROM workspace_settings WHERE id = 1), 'Readout'),
           'default', now(), now()
    """

    execute """
    INSERT INTO memberships (id, user_id, workspace_id, role, inserted_at, updated_at)
    SELECT gen_random_uuid(), id, '#{@default_id}', role, now(), now()
    FROM users WHERE role <> 'owner'
    """

    alter table(:users) do
      add :last_workspace_id, references(:workspaces, type: :binary_id, on_delete: :nilify_all)
    end

    alter table(:users_tokens) do
      add :workspace_id, references(:workspaces, type: :binary_id, on_delete: :nilify_all)
    end

    # A constant default tags both existing rows and inserts from the previous release.
    # System audit entries may explicitly use NULL.
    for table <- @workspace_tables do
      alter table(table) do
        add :workspace_id, references(:workspaces, type: :binary_id, on_delete: :restrict),
          default: @default_id,
          null: table == :audit_events
      end

      create index(table, [:workspace_id])
    end

    drop index(:invitations, [:email], name: :invitations_pending_email_index)

    create unique_index(:invitations, [:workspace_id, :email],
             where: "accepted_at IS NULL AND revoked_at IS NULL",
             name: :invitations_pending_email_index
           )

    # Enforce the same workspace on relationships used by the public viewer and jobs.
    for parent <- [:documents, :rooms] do
      create unique_index(parent, [:id, :workspace_id])
    end

    for {table, column, parent} <- related_tables() do
      execute """
      ALTER TABLE #{table} ADD CONSTRAINT #{table}_#{column}_workspace_fkey
      FOREIGN KEY (#{column}, workspace_id) REFERENCES #{parent} (id, workspace_id)
      """
    end

    execute """
    CREATE FUNCTION readout_sync_legacy_membership() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF current_setting('readout.memberships_managed', true) = 'on'
         OR (TG_OP = 'INSERT' AND NEW.last_workspace_id IS NOT NULL) THEN
        RETURN NEW;
      END IF;

      IF NEW.role = 'owner' THEN
        DELETE FROM memberships WHERE user_id = NEW.id AND workspace_id = '#{@default_id}';
      ELSE
        INSERT INTO memberships (id, user_id, workspace_id, role, inserted_at, updated_at)
        VALUES (gen_random_uuid(), NEW.id, '#{@default_id}', NEW.role, now(), now())
        ON CONFLICT (user_id, workspace_id) DO UPDATE SET role = EXCLUDED.role, updated_at = now();
      END IF;
      RETURN NEW;
    END;
    $$
    """

    execute """
    CREATE TRIGGER readout_sync_legacy_membership
    AFTER INSERT OR UPDATE OF role ON users
    FOR EACH ROW EXECUTE FUNCTION readout_sync_legacy_membership()
    """

    execute """
    CREATE FUNCTION readout_sync_legacy_workspace() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      UPDATE workspaces SET name = NEW.name, updated_at = NEW.updated_at WHERE id = '#{@default_id}';
      RETURN NEW;
    END;
    $$
    """

    execute """
    CREATE TRIGGER readout_sync_legacy_workspace
    AFTER INSERT OR UPDATE OF name ON workspace_settings
    FOR EACH ROW EXECUTE FUNCTION readout_sync_legacy_workspace()
    """
  end

  def down do
    # The legacy application would merge the data and visibility of multiple
    # workspaces. After multi-workspace use, roll back with a pre-cutover backup.
    execute """
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM workspaces WHERE id <> '#{@default_id}' OR archived_at IS NOT NULL)
        OR EXISTS (
          SELECT 1 FROM users u WHERE u.role <> 'owner' AND NOT EXISTS (
            SELECT 1 FROM memberships m WHERE m.user_id = u.id AND m.workspace_id = '#{@default_id}'
          )
        ) THEN
        RAISE EXCEPTION 'Cannot collapse workspace isolation into the legacy model';
      END IF;
    END;
    $$
    """

    execute "DROP TRIGGER readout_sync_legacy_workspace ON workspace_settings"
    execute "DROP FUNCTION readout_sync_legacy_workspace()"
    execute "DROP TRIGGER readout_sync_legacy_membership ON users"
    execute "DROP FUNCTION readout_sync_legacy_membership()"

    execute """
    INSERT INTO workspace_settings (id, name, inserted_at, updated_at)
    SELECT 1, name, inserted_at, updated_at FROM workspaces WHERE id = '#{@default_id}'
    ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, updated_at = EXCLUDED.updated_at
    """

    execute """
    UPDATE users u SET role = m.role FROM memberships m
    WHERE u.id = m.user_id AND u.role <> 'owner' AND m.workspace_id = '#{@default_id}'
    """

    for {table, column, _parent} <- related_tables() do
      execute "ALTER TABLE #{table} DROP CONSTRAINT #{table}_#{column}_workspace_fkey"
    end

    drop index(:invitations, [:workspace_id, :email], name: :invitations_pending_email_index)

    for table <- @workspace_tables do
      alter table(table) do
        remove :workspace_id
      end
    end

    create unique_index(:invitations, [:email],
             where: "accepted_at IS NULL AND revoked_at IS NULL",
             name: :invitations_pending_email_index
           )

    alter table(:users) do
      remove :last_workspace_id
    end

    alter table(:users_tokens) do
      remove :workspace_id
    end

    drop table(:memberships)
    drop table(:workspaces)
  end

  defp related_tables do
    [
      {:room_documents, :room_id, :rooms},
      {:room_documents, :document_id, :documents},
      {:links, :document_id, :documents},
      {:links, :room_id, :rooms},
      {:document_subscriptions, :document_id, :documents},
      {:notifications, :document_id, :documents}
    ]
  end
end
