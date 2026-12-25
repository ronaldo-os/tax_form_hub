require "test_helper"

class UiDesignStandardizationTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = User.create!(
      email: "ui_std_#{Time.now.to_i}_#{rand(10000)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @company = Company.create!(
      name: "Standard UI Corp",
      country: "Philippines",
      user: @user
    )
    @user.update!(company: @company)

    @invoice = Invoice.create!(
      user: @user,
      sale_from: @company,
      recipient_company: @company,
      invoice_type: "sale",
      invoice_category: "standard",
      invoice_number: "INV-UI-#{Time.now.to_i}",
      issue_date: Date.current,
      currency: "PHP",
      status: "sent",
      line_items_data: [
        {
          "description" => "Monthly Plan",
          "quantity" => "1",
          "price" => "1000.00",
          "tax" => "0",
          "optional_fields" => {
            "subscription" => {
              "billing_cycle" => "monthly",
              "start_date" => (Date.current - 1.month).to_s,
              "end_date" => (Date.current + 11.months).to_s
            }
          }
        }
      ],
      total: { "grand_total" => "1000.00" }
    )

    @app_css_source = File.read(Rails.root.join("app/assets/stylesheets/src/application.css"))
    @critical_css_source = File.read(Rails.root.join("app/assets/stylesheets/src/critical.css"))
    @app_css_build = File.read(Rails.root.join("app/assets/builds/application.css"))
    @critical_css_build = File.read(Rails.root.join("app/assets/builds/critical.css"))
    @ui_standard_css = File.read(Rails.root.join("app/assets/stylesheets/ui_standard.css"))
    @responsive_css = File.read(Rails.root.join("app/assets/stylesheets/responsive.css"))
  end

  test "defines unified Messages-standard UI tokens across source and built stylesheets for light and dark themes" do
    [ @app_css_source, @critical_css_source, @app_css_build, @critical_css_build ].each do |css|
      assert_includes css, "--ui-font-sans"
      assert_includes css, "--ui-surface"
      assert_includes css, "--ui-surface-subtle"
      assert_includes css, "--ui-surface-hover"
      assert_includes css, "--ui-border"
      assert_includes css, "--ui-border-strong"
      assert_includes css, "--ui-text"
      assert_includes css, "--ui-text-secondary"
      assert_includes css, "--ui-text-muted"
      assert_includes css, "--ui-accent"
      assert_includes css, "--ui-radius-card"
      assert_includes css, "--ui-shadow-card"
    end

    assert_includes @app_css_source, '@import "../ui_standard.css";'
    assert_includes @ui_standard_css, ".ui-page-shell"
    assert_includes @ui_standard_css, ".ui-card-header"
    assert_includes @ui_standard_css, ".ui-badge"
    assert_includes @ui_standard_css, ".ui-empty-state"
    assert_includes @app_css_build, ".ui-card-header"
  end

  test "removes heavy legacy 3D drop shadows from cards in favor of flat 1px bordered surfaces" do
    refute_includes @app_css_source, "0 10px 25px -5px rgba(0, 0, 0, 0.08)"
    refute_includes @responsive_css, "0 10px 25px -5px rgba(0, 0, 0, 0.08)"
    refute_includes @responsive_css, "0 12px 28px -4px rgba(0, 174, 255, 0.35)"
  end

  test "all core application pages render successfully with standardized container width, padding, and components" do
    sign_in @user

    # Messages (gold standard)
    get messages_path
    assert_response :success
    assert_select ".messages-inbox-page.container.px-3.px-md-4.py-4"
    assert_select ".container-fluid", count: 0

    # Announcements
    get company_announcements_path
    assert_response :success
    assert_select ".messages-inbox-page.container.px-3.px-md-4.py-4"
    assert_select ".container-fluid", count: 0

    # Dashboard (full-width container-fluid)
    get root_path
    assert_response :success
    assert_select ".analytics-dashboard-page.container-fluid.px-3.px-md-4.py-4"

    # Taxes
    get tax_submissions_home_path
    assert_response :success
    assert_select ".tax-submissions-page.container.px-3.px-md-4.py-4"
    assert_select ".container-fluid", count: 0

    get tax_submissions_path
    assert_response :success
    assert_select ".tax-submissions-page.container.px-3.px-md-4.py-4"
    assert_select ".container-fluid", count: 0

    # Invoices (Index, New, Show)
    get invoices_path
    assert_response :success
    assert_select ".invoices-page.container.px-3.px-md-4.py-4"
    assert_select ".container-fluid", count: 0

    get new_invoice_path
    assert_response :success
    assert_select ".invoice-form-page.container.px-3.px-md-4.py-4 .ui-page-shell"
    assert_select ".container-fluid", count: 0

    get invoice_path(@invoice)
    assert_response :success
    assert_select ".container.px-3.px-md-4.py-4 .invoice-view-header a.btn-back"
    assert_select ".container-fluid", count: 0

    # Subscriptions (Index, Show)
    get subscriptions_path
    assert_response :success
    assert_select ".subscriptions-page.container.px-3.px-md-4.py-4"
    assert_select ".container-fluid", count: 0

    get subscription_path(@invoice)
    assert_response :success
    assert_select ".subscriptions-page.container.px-3.px-md-4.py-4 .ui-page-shell"
    assert_select ".ui-card-header"
    assert_select ".container-fluid", count: 0

    # Locations
    get locations_path
    assert_response :success
    assert_select ".locations-page.container.px-3.px-md-4.py-4 .ui-top-bar"
    assert_select ".container-fluid", count: 0

    # Network
    get networks_path
    assert_response :success
    assert_select ".networks-page.container.px-3.px-md-4.py-4"
    assert_select ".container-fluid", count: 0

    # Notifications (Unified Messages-style inbox shell)
    get notifications_path
    assert_response :success
    assert_select ".notifications-center-page.container.px-3.px-md-4.py-4 .ui-page-shell"
    assert_select "#notifications_inbox_card.notifications-inbox-card"
    assert_select ".notifications-inbox-toolbar"
    assert_select ".container-fluid", count: 0

    # Company Profile (Edit & Visitor)
    get companies_path
    assert_response :success
    assert_select ".companies-page.container.px-3.px-md-4.py-4"
    assert_select ".container-fluid", count: 0

    get company_path(@company)
    assert_response :success
    assert_select ".companies-page.container.px-3.px-md-4.py-4"
    assert_select ".container-fluid", count: 0

    # User Profile
    get edit_profile_path
    assert_response :success
    assert_select ".profile-edit-page .profile-edit-sheet"
    assert_select ".container-fluid", count: 0

    # 404 Error Page
    get "/nonexistent-standardized-route-check"
    assert_response :not_found
    assert_select ".container.ui-status-page .ui-status-card"
    assert_select ".container-fluid", count: 0
  end
end
