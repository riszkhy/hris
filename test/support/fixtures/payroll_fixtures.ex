defmodule Hris.PayrollFixtures do
  @moduledoc """
  Test helpers for Hris.Payroll (FR-07). Semua angka di sini adalah
  data uji untuk verifikasi hitungan, bukan seed/demo perusahaan.
  """

  alias Hris.Overtime.Request
  alias Hris.OvertimeFixtures
  alias Hris.Payroll
  alias Hris.Repo

  @doc """
  Profil pajak lengkap (Sprint 19): TK/0, klasifikasi usulan status,
  NPWP valid. `attrs` menimpa field profil; alasan otomatis bila
  saldo awal diisi.
  """
  def tax_profile_fixture(employee, tax_year \\ 2026, attrs \\ %{}) do
    defaults = %{
      "tax_year" => tax_year,
      "ptkp_status" => "tk0",
      "tax_class" => Hris.Payroll.Tax.suggested_tax_class(employee.status),
      "npwp_status" => "valid"
    }

    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)

    {:ok, profile} =
      Payroll.upsert_tax_profile(
        employee,
        Map.merge(defaults, attrs),
        nil,
        "data uji Sprint 19"
      )

    profile
  end

  @doc """
  Konfigurasi gaji lengkap karyawan tetap (angka uji UAT-08).
  Sekalian profil pajak 2026+2027 supaya slip tidak incomplete
  (Sprint 19); `tax_profile: false` untuk menguji profil kosong.
  """
  def salary_config_fixture(employee, attrs \\ %{}) do
    {tax_profile?, attrs} = Map.pop(attrs, :tax_profile, true)

    if tax_profile? do
      tax_profile_fixture(employee, 2026)
      tax_profile_fixture(employee, 2027)
    end

    defaults =
      if employee.status == "harian" do
        %{daily_wage: 150_000, meal_daily_rate: 25_000, transport_daily_rate: 20_000}
      else
        %{
          basic_salary: 4_300_000,
          allowance: 450_000,
          meal_daily_rate: 25_000,
          transport_daily_rate: 20_000
        }
      end

    {:ok, config} = Payroll.upsert_salary_config(employee, Map.merge(defaults, attrs))
    config
  end

  @doc "Lembur disetujui langsung di database (tanggal/jam Jakarta)."
  def approved_overtime_fixture(employee, date, start_time, end_time, attrs \\ %{}) do
    {:ok, request} =
      %Request{}
      |> Request.changeset(
        Map.merge(
          %{
            employee_id: employee.id,
            planned_start_at: OvertimeFixtures.jakarta_utc(date, start_time),
            planned_end_at: OvertimeFixtures.jakarta_utc(date, end_time),
            reason: "Lembur uji",
            rate_mode: if(employee.status == "harian", do: "flat", else: "per_jam"),
            day_type: "biasa",
            status: "disetujui"
          },
          Map.new(attrs)
        )
      )
      |> Repo.insert()

    request
  end

  @doc """
  Terbitkan run lewat alur maker-checker Sprint 22: karyawan tanpa
  slip diputuskan dilewatkan (data uji), maker mengajukan,
  System Admin lain menyetujui, maker/HR menerbitkan.
  Mengembalikan `{:ok, published}`.
  """
  def publish_via_approval!(run, maker \\ nil) do
    excluded_ids = run |> Payroll.list_run_exclusions() |> Enum.map(& &1.employee_id)

    for entry <- Payroll.missing_config_employees(run),
        entry.employee.id not in excluded_ids do
      {:ok, _} =
        Payroll.add_run_exclusion(run, entry.employee.id, "data uji: dilewatkan", maker)
    end

    {:ok, submitted} = Payroll.submit_run(run, maker)
    checker = Hris.EmployeesFixtures.user_with_role_fixture("system_admin")
    {:ok, approved} = Payroll.approve_run(submitted, checker)
    publisher = maker || Hris.EmployeesFixtures.user_with_role_fixture("hr")
    Payroll.publish_run(approved, publisher)
  end

  @doc "User pemeriksa payroll (role custom finance contoh migrasi)."
  def checker_user_fixture do
    Hris.Roles.seed_builtin!()

    role =
      case Hris.Roles.get_role_by_slug("finance") do
        nil ->
          {:ok, role} =
            %Hris.Accounts.Role{builtin: false}
            |> Hris.Accounts.Role.changeset(%{name: "Finance", slug: "finance"})
            |> Repo.insert()

          for permission <- ["dashboard.view", "payroll.view", "payroll.approve"] do
            %Hris.Accounts.RolePermission{}
            |> Hris.Accounts.RolePermission.changeset(%{
              role_id: role.id,
              permission: permission
            })
            |> Repo.insert(on_conflict: :nothing, conflict_target: [:role_id, :permission])
          end

          role

        role ->
          role
      end

    user = Hris.AccountsFixtures.user_fixture()

    {:ok, user} =
      user
      |> Hris.Accounts.User.role_id_changeset(%{role_id: role.id})
      |> Repo.update()

    Hris.Authorization.preload_user(user)
  end

  @doc "Atur konfigurasi tarif lembur untuk satu test, pulihkan sesudahnya."
  def put_overtime_config(overrides) do
    previous = Application.get_env(:hris, :overtime, [])
    Application.put_env(:hris, :overtime, Keyword.merge(previous, overrides))

    ExUnit.Callbacks.on_exit(fn ->
      Application.put_env(:hris, :overtime, previous)
    end)
  end

  @doc "Atur konfigurasi payroll (BPJS/toggle) untuk satu test."
  def put_payroll_config(overrides) do
    previous = Application.get_env(:hris, :payroll, [])
    Application.put_env(:hris, :payroll, Keyword.merge(previous, overrides))
    ExUnit.Callbacks.on_exit(fn -> Application.put_env(:hris, :payroll, previous) end)
  end
end
