require "test_helper"

class EditProfileUnsavedChangesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = User.create!(
      email: "profile_test_#{Time.now.to_i}_#{rand(1000)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure",
      currency: "PHP"
    )
    @company = Company.create!(name: "Profile Corp", user: @user)
    @user.update(company: @company)
  end

  test "edit profile page renders all editable fields required for unsaved change detection" do
    sign_in @user
    get edit_profile_path
    assert_response :success

    # Form with explicit ID
    assert_select "form#edit_profile_form"

    # 1. Avatar field
    assert_select "input#profile_image_input[type='file']"

    # 2. Email Address field with baseline data-initial-value
    assert_select "input#user_email[type='email'][data-initial-value=?]", @user.email

    # 3. Preferred Dashboard Currency with baseline data-initial-value
    assert_select "select#user_currency_select[data-initial-value=?]", "PHP"

    # 4. New Password
    assert_select "input#password[type='password']"

    # 5. Confirm New Password
    assert_select "input#password_confirmation[type='password']"

    # 6. Current Password with autocomplete new-password
    assert_select "input#current_password[type='password'][autocomplete='new-password']"

    # Back button
    assert_select "a[data-behavior='back-button']"

    # Submit button (disabled by default until changes are made)
    assert_select "button#update-profile-btn[type='submit'][disabled]"

    # Avatar actions (inline Change photo button + Remove text link)
    assert_select "label#change_photo_btn[for='profile_image_input']", text: "Change photo"
    assert_select "button#remove_profile_image_btn", text: "Remove"
    assert_select "input#remove_profile_image_input[type='hidden'][value='0']"

    # Smart save bar with Discard action
    assert_select "#profile_save_bar button#discard-profile-btn", text: "Discard"
  end

  test "validation errors render inline beneath inputs without top-of-page alert banner" do
    sign_in @user
    put profile_path, params: {
      user: {
        email: "not-a-valid-email",
        currency: "PHP"
      }
    }

    assert_response :unprocessable_entity
    assert_nil flash[:alert]
    assert_select "#user_email.is-invalid"
    assert_select "#user_email_error", text: /invalid/i
    assert_select "#profile_save_bar.is-dirty"
    assert_select "button#update-profile-btn:not([disabled])"
  end

  test "removing profile photo purges attached image cleanly" do
    @user.profile_image.attach(
      io: StringIO.new("\x89PNG\r\n\x1A\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1F\x15\xC4\x89\x00\x00\x00\nIDATx\x9Cc\x00\x01\x00\x00\x05\x00\x01\r\n-\xB4\x00\x00\x00\x00IEND\xAEB`\x82"),
      filename: "avatar.png",
      content_type: "image/png"
    )
    assert @user.profile_image.attached?

    sign_in @user
    get edit_profile_path
    assert_response :success
    assert_select "button#remove_profile_image_btn:not(.d-none)"

    put profile_path, params: {
      user: {
        email: @user.email,
        currency: @user.currency,
        remove_profile_image: "1"
      }
    }
    assert_redirected_to edit_profile_path
    assert_not @user.reload.profile_image.attached?
  end

  test "edit profile page includes turbo-cache-control no-cache to prevent dirty cache retention" do
    sign_in @user
    get edit_profile_path
    assert_response :success
    assert_select "head meta[name='turbo-cache-control'][content='no-cache']"
  end

  test "saving profile successfully updates fields and redirects back to edit_profile_path" do
    sign_in @user
    new_email = "updated_#{Time.now.to_i}@example.com"
    put profile_path, params: {
      user: {
        email: new_email,
        currency: "USD"
      }
    }
    assert_response :redirect
    follow_redirect!
    assert_response :success
    assert_equal new_email, @user.reload.email
    assert_equal "USD", @user.currency
  end
end
