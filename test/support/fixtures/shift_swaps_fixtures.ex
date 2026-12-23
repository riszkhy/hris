defmodule Hris.ShiftSwapsFixtures do
  @moduledoc """
  Test helpers tukar shift (FR-18 Sprint 20): organisasi kecil
  departemen Produksi, atasan, karyawan Pagi/Sore/Malam berakun
  aktif, tanggal tukar H+3 dari hari Jakarta, `now` tetap
  08.00 WIB hari ini supaya batas 24/12 jam deterministik.
  """

  alias Hris.{Attendance, EmployeesFixtures, Scheduling}

  def hr_user, do: EmployeesFixtures.user_with_role_fixture("hr")

  @doc "Karyawan + akun aktif terhubung. Mengembalikan %{employee, user}."
  def person(attrs \\ %{}, role \\ "karyawan") do
    {account, attrs} = Map.pop(attrs, :account, true)
    user = if account, do: EmployeesFixtures.user_with_role_fixture(role)

    employee =
      EmployeesFixtures.employee_fixture(
        Map.merge(attrs, if(user, do: %{user_id: user.id}, else: %{}))
      )

    %{employee: employee, user: user}
  end

  def shift(name, start_time, end_time) do
    {:ok, shift} =
      Scheduling.create_shift(%{
        name: "#{name} #{System.unique_integer([:positive])}",
        kind: "produksi",
        start_time: start_time,
        end_time: end_time,
        break_minutes: 60
      })

    shift
  end

  def assign(employee, shift, from, until \\ nil) do
    {:ok, assignment} =
      Scheduling.create_assignment(%{
        employee_id: employee.id,
        shift_id: shift.id,
        effective_from: from,
        effective_until: until
      })

    assignment
  end

  @doc """
  Organisasi dasar: atasan + A (Pagi) + B (Sore) satu departemen
  + jabatan sama, penugasan periode terbuka mulai H-10.
  """
  def org do
    today = Attendance.jakarta_today()

    department =
      EmployeesFixtures.department_fixture(%{
        name: "Produksi Uji #{System.unique_integer([:positive])}"
      })

    position = EmployeesFixtures.position_fixture()
    pagi = shift("Pagi", ~T[07:00:00], ~T[15:00:00])
    sore = shift("Sore", ~T[15:00:00], ~T[23:00:00])
    malam = shift("Malam", ~T[23:00:00], ~T[07:00:00])

    supervisor =
      person(
        %{name: "Atasan Uji", department_id: department.id, position_id: position.id},
        "atasan"
      )

    a =
      person(%{
        name: "Andi Pagi",
        department_id: department.id,
        position_id: position.id,
        supervisor_id: supervisor.employee.id
      })

    b =
      person(%{
        name: "Budi Sore",
        department_id: department.id,
        position_id: position.id,
        supervisor_id: supervisor.employee.id
      })

    from = Date.add(today, -10)
    assign(a.employee, pagi, from)
    assign(b.employee, sore, from)

    %{
      today: today,
      date: Date.add(today, 3),
      now: jakarta_datetime(today, ~T[08:00:00]),
      department: department,
      position: position,
      pagi: pagi,
      sore: sore,
      malam: malam,
      supervisor: supervisor,
      a: a,
      b: b,
      hr: hr_user()
    }
  end

  def jakarta_datetime(date, time) do
    date
    |> NaiveDateTime.new!(time)
    |> Attendance.jakarta_to_utc()
  end

  @doc "Pengajuan tunjuk A -> B bentuk shift tanggal ctx.date."
  def request_fixture(ctx, attrs \\ %{}) do
    params =
      Map.merge(
        %{
          "kind" => "shift",
          "requester_date" => Date.to_iso8601(ctx.date),
          "counterpart_id" => ctx.b.employee.id,
          "reason" => "Alasan rahasia uji"
        },
        attrs
      )

    {:ok, request} = Hris.ShiftSwaps.create_request(ctx.a.user, params, now: ctx.now)
    request
  end

  @doc "Pengajuan sampai menunggu atasan (rekan setuju)."
  def pending_approver_fixture(ctx, attrs \\ %{}) do
    request = request_fixture(ctx, attrs)

    {:ok, request} =
      Hris.ShiftSwaps.counterpart_decide(ctx.b.user, request.id, "setuju", nil, now: ctx.now)

    request
  end

  @doc "Pengajuan disetujui penuh (peringatan dikonfirmasi)."
  def approved_fixture(ctx, attrs \\ %{}) do
    request = pending_approver_fixture(ctx, attrs)

    {:ok, request} =
      Hris.ShiftSwaps.approver_decide(
        ctx.supervisor.user,
        request.id,
        "setuju",
        %{"confirm_warnings" => "true"},
        now: ctx.now
      )

    request
  end
end
