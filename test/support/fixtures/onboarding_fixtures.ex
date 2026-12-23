defmodule Hris.OnboardingFixtures do
  @moduledoc "Test helpers for Hris.Onboarding (FR-15 Sprint 17)."

  alias Hris.{Attendance, Onboarding}
  alias Hris.EmployeesFixtures

  def hr_user, do: EmployeesFixtures.user_with_role_fixture("hr")

  @doc "Template bawaan ter-seed (12 tugas manufaktur)."
  def template_fixture, do: Onboarding.seed_default_template!()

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
  Organisasi uji: HR, departemen/jabatan, atasan berakun, karyawan
  tetap berakun di bawah atasan itu (mulai hari ini Jakarta).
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
          hire_date: Date.add(today, -365)
        },
        "atasan"
      )

    employee =
      employee_with_account(%{
        name: "Baru Uji",
        status: "tetap",
        supervisor_id: supervisor.employee.id,
        department_id: department.id,
        position_id: position.id,
        hire_date: today
      })

    %{
      hr: hr,
      template: template,
      department: department,
      position: position,
      supervisor: supervisor,
      employee: employee,
      today: today
    }
  end

  @doc "Mulai onboarding manual karyawan org; kembalikan onboarding ter-preload."
  def onboarding_fixture(%{hr: hr, employee: %{employee: employee}}) do
    {:ok, onboarding} = Onboarding.start_onboarding(hr, employee.id, %{})
    onboarding
  end

  @doc "Tugas onboarding berdasarkan jenis/judul mengandung teks."
  def task_by_kind(onboarding, kind) do
    Enum.find(onboarding.tasks, &(&1.kind == kind))
  end

  def task_by_title(onboarding, fragment) do
    Enum.find(onboarding.tasks, &String.contains?(&1.title, fragment))
  end
end
