defmodule Readout.Repo.Migrations.AddUserTour do
  use Ecto.Migration

  # The first-time walkthrough. `tour_completed_at` is set when someone
  # finishes or skips it (nil means it shows on their next app page);
  # `tour_step` keeps their place while the tour moves between pages.
  #
  # People who already use Readout have had their first sign-in, so they are
  # marked as done; they can still take it from the help panel.
  def up do
    alter table(:users) do
      add :tour_completed_at, :utc_datetime
      add :tour_step, :integer, null: false, default: 0
    end

    execute "UPDATE users SET tour_completed_at = date_trunc('second', now() AT TIME ZONE 'utc')"
  end

  def down do
    alter table(:users) do
      remove :tour_completed_at
      remove :tour_step
    end
  end
end
