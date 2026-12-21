defmodule Hris.TrainingFixtures do
  @moduledoc "Test helpers for Hris.Training (FR-14 Sprint 16)."

  alias Hris.{Attendance, Training}
  alias Hris.EmployeesFixtures

  def hr_user, do: EmployeesFixtures.user_with_role_fixture("hr")

  @doc "Karyawan + akun aktif terhubung. Mengembalikan %{employee, user}."
  def employee_with_account(attrs \\ %{}, role \\ "karyawan") do
    {account, attrs} = Map.pop(attrs, :account, true)
    user = if account, do: EmployeesFixtures.user_with_role_fixture(role)

    employee =
      EmployeesFixtures.employee_fixture(
        Map.merge(attrs, if(user, do: %{user_id: user.id}, else: %{}))
      )

    %{employee: employee, user: user}
  end

  def catalog_fixture(actor, attrs \\ %{}) do
    attrs =
      Enum.into(attrs, %{
        "title" => "Pelatihan #{System.unique_integer([:positive])}",
        "category" => "keselamatan_k3",
        "provider_kind" => "internal"
      })

    {:ok, catalog} = Training.create_catalog(actor, attrs)
    catalog
  end

  @doc """
  Sesi terjadwal. Opsi attrs: catalog, starts_at/ends_at (DateTime
  UTC), capacity, location, trainer_employee_id, biaya.
  Bawaan: besok 09.00-15.00 WIB, kapasitas 2.
  """
  def session_fixture(actor, attrs \\ %{}) do
    catalog = Map.get(attrs, :catalog) || catalog_fixture(actor)
    tomorrow = Date.add(Attendance.jakarta_today(), 1)

    defaults = %{
      "catalog_id" => catalog.id,
      "starts_at" => jakarta_datetime(tomorrow, ~T[09:00:00]),
      "ends_at" => jakarta_datetime(tomorrow, ~T[15:00:00]),
      "location" => "Ruang pelatihan",
      "capacity" => 2
    }

    attrs =
      attrs
      |> Map.delete(:catalog)
      |> Map.new(fn {key, value} -> {to_string(key), value} end)

    {:ok, session} = Training.create_session(actor, Map.merge(defaults, attrs))
    session
  end

  @doc "DateTime UTC dari tanggal + jam dinding Jakarta."
  def jakarta_datetime(date, time) do
    date
    |> NaiveDateTime.new!(time)
    |> Attendance.jakarta_to_utc()
  end

  @doc "Daftarkan peserta (konflik dikonfirmasi) dan kembalikan baris peserta."
  def participant_fixture(actor, session, employee) do
    {:ok, participant} =
      Training.register_participant(actor, session, employee.id, confirm_conflicts: true)

    participant
  end

  @doc "Peserta selesai: hadir + penyelesaian selesai (sesi dimajukan ke berjalan)."
  def completed_participant_fixture(actor, session, employee) do
    participant = participant_fixture(actor, session, employee)

    if Training.get_session!(session.id).status == "terjadwal" do
      {:ok, _} = Training.start_session(actor, session)
    end

    {:ok, participant} = Training.record_attendance(actor, participant, "hadir")
    {:ok, participant} = Training.record_completion(actor, participant, "selesai")
    participant
  end
end
