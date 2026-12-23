defmodule Hris.OffboardingFixtures do
  @moduledoc "Test helpers for Hris.Offboarding (FR-16 Sprint 18)."

  alias Hris.{Attendance, Offboarding}
  alias Hris.EmployeesFixtures

  def hr_user, do: EmployeesFixtures.user_with_role_fixture("hr")

  @doc "Template bawaan ter-seed (14 tugas manufaktur)."
  def template_fixture, do: Offboarding.seed_default_template!()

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

  @doc """
  Organisasi uji: HR, departemen/jabatan, atasan berakun,
  karyawan tetap berakun di bawah atasan itu (masuk 2 tahun lalu,
  hari terakhir default 14 hari lagi).
  """
  def org do
    hr = hr_user()
    template = template_fixture()
    department = EmployeesFixtures.department_fixture()
    position = EmployeesFixtures.position_fixture(%{department_id: department.id})
    today = Attendance.jakarta_today()

    supervisor =
      employee_with_account(
        %{
          name: "Atasan Uji",
          department_id: department.id,
          position_id: position.id,
          hire_date: Date.add(today, -1500)
        },
        "atasan"
      )

    employee =
      employee_with_account(%{
        name: "Keluar Uji",
        status: "tetap",
        supervisor_id: supervisor.employee.id,
        department_id: department.id,
        position_id: position.id,
        hire_date: Date.add(today, -730)
      })

    %{
      hr: hr,
      template: template,
      department: department,
      position: position,
      supervisor: supervisor,
      employee: employee,
      today: today,
      effective_on: Date.add(today, 14)
    }
  end

  @doc "Mulai offboarding resign karyawan org; kembalikan offboarding ter-preload."
  def offboarding_fixture(
        %{hr: hr, employee: %{employee: employee}, effective_on: effective_on},
        attrs \\ %{}
      ) do
    attrs =
      Map.merge(
        %{
          "exit_type" => "resign",
          "effective_on" => Date.to_iso8601(effective_on),
          "notice_on" => Date.to_iso8601(Date.add(effective_on, -30))
        },
        attrs
      )

    {:ok, offboarding} = Offboarding.start_offboarding(hr, employee.id, attrs)
    offboarding
  end

  @doc "Tugas offboarding berdasarkan jenis/judul mengandung teks."
  def task_by_kind(offboarding, kind) do
    Enum.find(offboarding.tasks, &(&1.kind == kind))
  end

  def task_by_title(offboarding, fragment) do
    Enum.find(offboarding.tasks, &String.contains?(&1.title, fragment))
  end
end
