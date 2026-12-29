require "test_helper"

class BackNavigationTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = User.create!(
      email: "nav_test_#{Time.now.to_i}_#{rand(10000)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @company = Company.create!(name: "Test Corp", country: "Philippines", user: @user)
    @user.update!(company: @company)
    sign_in @user
  end

  test "invoices show back button uses stored referrer when present" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "draft"
    )

    referrer_url = invoices_url(tab: "sent-quotes")
    get invoice_url(invoice), headers: { "HTTP_REFERER" => referrer_url }
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", referrer_url
  end

  test "invoices show back button falls back to invoices_path when referrer is absent" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "draft"
    )

    get invoice_url(invoice)
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", invoices_path
  end

  test "invoices edit back button uses stored referrer when present" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "draft"
    )

    referrer_url = invoice_url(invoice)
    get edit_invoice_url(invoice), headers: { "HTTP_REFERER" => referrer_url }
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", referrer_url
  end

  test "companies index back button uses stored referrer when present" do
    referrer_url = root_url
    get companies_url, headers: { "HTTP_REFERER" => referrer_url }
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", referrer_url
  end

  test "subscriptions_show_back_button_uses_stored_referrer_when_present" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "sent",
      currency: "USD",
      line_items_data: [
        {
          "description" => "Enterprise SaaS Plan",
          "quantity" => "1",
          "price" => "250.00",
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
      total: { "grand_total" => "250.00" }
    )

    referrer_url = subscriptions_url(tab: "sales")
    get subscription_url(invoice), headers: { "HTTP_REFERER" => referrer_url }
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", referrer_url
  end

  test "tax submissions index back button uses stored referrer when present" do
    referrer_url = tax_submissions_home_url
    get tax_submissions_url, headers: { "HTTP_REFERER" => referrer_url }
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", referrer_url
  end

  test "tax submissions home does not render back button" do
    get tax_submissions_home_url
    assert_response :success
    assert_select "a[data-behavior='back-button']", count: 0
  end

  test "self-referencing referrer is ignored to prevent loops" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "draft"
    )

    initial_referrer = invoices_url(tab: "sales-invoices")
    get invoice_url(invoice), headers: { "HTTP_REFERER" => initial_referrer }
    assert_response :success
    assert_equal initial_referrer, session[:invoices_back_url]

    # Now make request where referrer is the same show url
    get invoice_url(invoice), headers: { "HTTP_REFERER" => invoice_url(invoice) }
    assert_response :success
    assert_equal initial_referrer, session[:invoices_back_url], "Self-referencing referrer should not overwrite previous back URL"
  end

  test "price adjustments show back button uses stored referrer when present" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "sent",
      currency: "PHP",
      price_adjustments: [
        {
          "description" => "Annual Inflation Adj",
          "frequency" => "annually",
          "amount" => "50",
          "unit" => "PHP",
          "charge_start_date" => "2026-06-01",
          "charge_end_date" => "2026-12-31"
        }
      ]
    )

    referrer_url = subscriptions_url(tab: "sales")
    get price_adjustment_url(invoice), headers: { "HTTP_REFERER" => referrer_url }
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", referrer_url
  end

  test "notifications index back button uses stored referrer when present" do
    referrer_url = invoices_url
    get notifications_url, headers: { "HTTP_REFERER" => referrer_url }
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", referrer_url
  end

  test "invoices show back button and breadcrumb preserve tab, subtab, and filter state from referrer" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "purchase",
      invoice_category: "standard",
      status: "approved",
      archived: true
    )

    referrer_url = invoices_url(tab: "purchase-invoices", subtab: "archived", status: "paid", search: "ACME", sort: "total", dir: "asc", page: 2)
    get invoice_url(invoice, tab: "purchase-invoices", subtab: "archived"), headers: { "HTTP_REFERER" => referrer_url }
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", referrer_url
    assert_select ".breadcrumb-item a[href=?]", invoices_path(tab: "purchase-invoices", subtab: "archived", status: "paid", search: "ACME", sort: "total", dir: "asc", page: 2), text: "Invoices"
    assert_select "head meta[name='turbo-cache-control'][content='no-cache']"
  end

  test "invoices show merges explicit tab and archived subtab when invoices referrer lacks them" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "purchase",
      invoice_category: "standard",
      status: "approved",
      archived: true
    )

    get invoice_url(invoice, tab: "purchase-invoices", subtab: "archived"), headers: { "HTTP_REFERER" => invoices_url }
    assert_response :success

    stored_uri = URI.parse(session[:invoices_back_url])
    assert_equal invoices_path, stored_uri.path
    assert_equal({ "tab" => "purchase-invoices", "subtab" => "archived" }, Rack::Utils.parse_query(stored_uri.query))
    assert_select "a[data-behavior='back-button'][href=?]", session[:invoices_back_url]
  end

  test "invoices show does not let stale session tab override explicit tab param when referrer is blank" do
    sale_invoice = Invoice.create!(
      user: @user,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "draft"
    )
    purchase_invoice = Invoice.create!(
      user: @user,
      invoice_type: "purchase",
      invoice_category: "standard",
      status: "approved",
      archived: true
    )

    # First visit from sales-invoices populates session[:invoices_back_url]
    get invoice_url(sale_invoice, tab: "sales-invoices"), headers: { "HTTP_REFERER" => invoices_url(tab: "sales-invoices") }
    assert_response :success
    assert_equal invoices_url(tab: "sales-invoices"), session[:invoices_back_url]

    # Opening a purchase archived invoice without referrer (e.g. new tab) should respect explicit tab/subtab
    get invoice_url(purchase_invoice, tab: "purchase-invoices", subtab: "archived")
    assert_response :success
    expected_path = invoices_path(tab: "purchase-invoices", subtab: "archived")
    assert_select "a[data-behavior='back-button'][href=?]", expected_path
  end

  test "invoices show preserves filter query params on blank-referrer reload when tab matches" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "purchase",
      invoice_category: "standard",
      status: "approved"
    )

    filtered_referrer = invoices_url(tab: "purchase-invoices", status: "paid", search: "ACME")
    get invoice_url(invoice, tab: "purchase-invoices"), headers: { "HTTP_REFERER" => filtered_referrer }
    assert_response :success
    assert_equal filtered_referrer, session[:invoices_back_url]

    # Reload without Referer header keeps the stored filtered back URL
    get invoice_url(invoice, tab: "purchase-invoices")
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", filtered_referrer
  end

  test "same-invoice sub-paths like edit do not overwrite invoices_back_url" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "sale",
      invoice_category: "quote",
      status: "draft"
    )

    origin_url = invoices_url(tab: "sent-quotes")
    get invoice_url(invoice, tab: "sent-quotes"), headers: { "HTTP_REFERER" => origin_url }
    assert_response :success
    assert_equal origin_url, session[:invoices_back_url]

    # User clicks Modify -> goes to edit page from show page
    get edit_invoice_url(invoice, tab: "sent-quotes"), headers: { "HTTP_REFERER" => invoice_url(invoice, tab: "sent-quotes") }
    assert_response :success

    # User returns to show page (either via Save/Update redirect or Edit's Back button)
    get invoice_url(invoice), headers: { "HTTP_REFERER" => edit_invoice_url(invoice, tab: "sent-quotes") }
    assert_response :success
    assert_equal origin_url, session[:invoices_back_url], "Returning from edit must not overwrite invoices_back_url with edit URL"
    assert_select "a[data-behavior='back-button'][href=?]", origin_url
    assert_select ".breadcrumb-item a[href=?]", invoices_path(tab: "sent-quotes"), text: "Invoices"
  end

  test "editing directly from invoices table and returning to show preserves original tab" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "sale",
      invoice_category: "quote",
      status: "draft"
    )

    origin_url = invoices_url(tab: "sent-quotes", subtab: "archived")
    get edit_invoice_url(invoice, tab: "sent-quotes", subtab: "archived"), headers: { "HTTP_REFERER" => origin_url }
    assert_response :success

    # After update redirects to show with edit page as referrer
    get invoice_url(invoice), headers: { "HTTP_REFERER" => edit_invoice_url(invoice, tab: "sent-quotes", subtab: "archived") }
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", origin_url
  end

  test "invoices show rejects external cross-origin referrer and invalid tab values" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "draft"
    )

    get invoice_url(invoice, tab: "evil-tab"), headers: { "HTTP_REFERER" => "https://evil.example.com/phish" }
    assert_response :success
    assert_nil session[:invoices_back_url]
    assert_select "a[data-behavior='back-button'][href=?]", invoices_path
  end

  test "invoices show preserves non-invoices referrer like messages" do
    invoice = Invoice.create!(
      user: @user,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "sent"
    )

    messages_referrer = messages_url
    get invoice_url(invoice, open_conversation: "true"), headers: { "HTTP_REFERER" => messages_referrer }
    assert_response :success
    assert_select "a[data-behavior='back-button'][href=?]", messages_referrer
    assert_select ".breadcrumb-item a[href=?]", invoices_path, text: "Invoices"
  end

  test "invoices datatable includes archived subtab in invoice show links" do
    archived_purchase = Invoice.create!(
      user: @user,
      invoice_number: "INV-ARCH-TAB-001",
      invoice_type: "purchase",
      invoice_category: "standard",
      status: "approved",
      archived: true
    )

    get datatable_data_invoices_path, params: {
      draw: "1",
      start: "0",
      length: "25",
      invoice_type: "purchase",
      archived: "true",
      quote: "false",
      tab: "purchase-invoices"
    }, headers: { "Accept" => "application/json" }

    assert_response :success
    json = JSON.parse(response.body)
    row = json["data"].find { |r| r["invoice_number"].include?("INV-ARCH-TAB-001") }
    assert_not_nil row
    link_href = Nokogiri::HTML::DocumentFragment.parse(row["invoice_number"]).at_css("a")&.attr("href")
    assert_equal invoice_path(archived_purchase, tab: "purchase-invoices", subtab: "archived"), link_href
  end

  test "invoices index disables turbo snapshot caching and syncs Turbo history on tab change" do
    get invoices_path(tab: "purchase-invoices")
    assert_response :success
    assert_select "head meta[name='turbo-cache-control'][content='no-cache']"

    table_url_sync_js = File.read(Rails.root.join("app/javascript/table_url_sync.js"))
    assert_includes table_url_sync_js, "window.Turbo.session.history.replace"
    assert_not_includes table_url_sync_js, "window.history.replaceState({}, '', newUrl)"

    index_invoice_js = File.read(Rails.root.join("app/javascript/index_invoice.js"))
    assert_includes index_invoice_js, "function isInvoicesIndexPage()"
  end
end
