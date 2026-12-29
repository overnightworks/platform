# Spec: GH-1, GH-9.
# tofu test cannot run import blocks, so each run plans only the listing, the default setup reads that follow from it and
# the conditions on both. A default setup read answers that it is off unless a run overrides it; each run overrides the
# listing.
mock_provider "github" {
  mock_data "github_rest_api" {
    defaults = {
      code    = 200
      headers = "{}"
      body    = "{\"state\": \"not-configured\"}"
    }
  }
}

run "a_listing_that_agrees_with_the_declarations_passes" {
  command = plan

  plan_options {
    target = [data.github_rest_api.organisation_repositories, data.github_rest_api.code_scanning_default_setup]
  }

  override_data {
    target = data.github_rest_api.organisation_repositories
    values = {
      code    = 200
      headers = "{}"
      body    = <<-JSON
        [
          {"name": "aco", "archived": false, "private": false, "fork": false},
          {"name": "agents", "archived": false, "private": false, "fork": false},
          {"name": "board", "archived": false, "private": false, "fork": false},
          {"name": "design", "archived": false, "private": false, "fork": false},
          {"name": "figure", "archived": false, "private": false, "fork": false},
          {"name": "hal", "archived": true, "private": false, "fork": false},
          {"name": "hopin", "archived": false, "private": false, "fork": false},
          {"name": "logline", "archived": false, "private": false, "fork": false},
          {"name": "marketplace", "archived": false, "private": false, "fork": false},
          {"name": "personas", "archived": false, "private": false, "fork": false},
          {"name": "platform", "archived": false, "private": false, "fork": false},
          {"name": "platform-secrets", "archived": false, "private": true, "fork": false},
          {"name": "presentator", "archived": false, "private": false, "fork": false},
          {"name": "quality", "archived": false, "private": false, "fork": false},
          {"name": "skat", "archived": false, "private": false, "fork": false},
          {"name": "songmaker", "archived": false, "private": false, "fork": false},
          {"name": "speech", "archived": false, "private": false, "fork": false},
          {"name": "tandem", "archived": false, "private": false, "fork": false},
          {"name": "video", "archived": false, "private": false, "fork": false},
          {"name": "webauth", "archived": false, "private": false, "fork": false},
          {"name": "ACE-Step-1.5", "archived": false, "private": false, "fork": true},
          {"name": "retired-project", "archived": true, "private": false, "fork": false}
        ]
      JSON
    }
  }

  assert {
    condition     = toset(keys(data.github_rest_api.code_scanning_default_setup)) == setsubtract(output.managed_repositories, ["platform-secrets"])
    error_message = "The default setup of every public managed repository is read, and of no private one."
  }
}

run "an_undeclared_listed_repository_fails" {
  command = plan

  plan_options {
    target = [data.github_rest_api.organisation_repositories, data.github_rest_api.code_scanning_default_setup]
  }

  override_data {
    target = data.github_rest_api.organisation_repositories
    values = {
      code    = 200
      headers = "{}"
      body    = <<-JSON
        [
          {"name": "aco", "archived": false, "private": false, "fork": false},
          {"name": "agents", "archived": false, "private": false, "fork": false},
          {"name": "board", "archived": false, "private": false, "fork": false},
          {"name": "design", "archived": false, "private": false, "fork": false},
          {"name": "figure", "archived": false, "private": false, "fork": false},
          {"name": "hal", "archived": true, "private": false, "fork": false},
          {"name": "hopin", "archived": false, "private": false, "fork": false},
          {"name": "logline", "archived": false, "private": false, "fork": false},
          {"name": "marketplace", "archived": false, "private": false, "fork": false},
          {"name": "personas", "archived": false, "private": false, "fork": false},
          {"name": "platform", "archived": false, "private": false, "fork": false},
          {"name": "platform-secrets", "archived": false, "private": true, "fork": false},
          {"name": "presentator", "archived": false, "private": false, "fork": false},
          {"name": "quality", "archived": false, "private": false, "fork": false},
          {"name": "skat", "archived": false, "private": false, "fork": false},
          {"name": "songmaker", "archived": false, "private": false, "fork": false},
          {"name": "speech", "archived": false, "private": false, "fork": false},
          {"name": "tandem", "archived": false, "private": false, "fork": false},
          {"name": "video", "archived": false, "private": false, "fork": false},
          {"name": "webauth", "archived": false, "private": false, "fork": false},
          {"name": "ACE-Step-1.5", "archived": false, "private": false, "fork": true},
          {"name": "undeclared", "archived": false, "private": false, "fork": false}
        ]
      JSON
    }
  }

  expect_failures = [output.managed_repositories]
}

run "a_managed_repository_missing_from_the_listing_fails" {
  command = plan

  plan_options {
    target = [data.github_rest_api.organisation_repositories, data.github_rest_api.code_scanning_default_setup]
  }

  override_data {
    target = data.github_rest_api.organisation_repositories
    values = {
      code    = 200
      headers = "{}"
      body    = <<-JSON
        [
          {"name": "agents", "archived": false, "private": false, "fork": false},
          {"name": "board", "archived": false, "private": false, "fork": false},
          {"name": "design", "archived": false, "private": false, "fork": false},
          {"name": "figure", "archived": false, "private": false, "fork": false},
          {"name": "hal", "archived": true, "private": false, "fork": false},
          {"name": "hopin", "archived": false, "private": false, "fork": false},
          {"name": "logline", "archived": false, "private": false, "fork": false},
          {"name": "marketplace", "archived": false, "private": false, "fork": false},
          {"name": "personas", "archived": false, "private": false, "fork": false},
          {"name": "platform", "archived": false, "private": false, "fork": false},
          {"name": "platform-secrets", "archived": false, "private": true, "fork": false},
          {"name": "presentator", "archived": false, "private": false, "fork": false},
          {"name": "quality", "archived": false, "private": false, "fork": false},
          {"name": "skat", "archived": false, "private": false, "fork": false},
          {"name": "songmaker", "archived": false, "private": false, "fork": false},
          {"name": "speech", "archived": false, "private": false, "fork": false},
          {"name": "tandem", "archived": false, "private": false, "fork": false},
          {"name": "video", "archived": false, "private": false, "fork": false},
          {"name": "webauth", "archived": false, "private": false, "fork": false},
          {"name": "ACE-Step-1.5", "archived": false, "private": false, "fork": true}
        ]
      JSON
    }
  }

  expect_failures = [output.managed_repositories]
}

run "a_managed_repository_listed_as_archived_fails" {
  command = plan

  plan_options {
    target = [data.github_rest_api.organisation_repositories, data.github_rest_api.code_scanning_default_setup]
  }

  override_data {
    target = data.github_rest_api.organisation_repositories
    values = {
      code    = 200
      headers = "{}"
      body    = <<-JSON
        [
          {"name": "aco", "archived": true, "private": false, "fork": false},
          {"name": "agents", "archived": false, "private": false, "fork": false},
          {"name": "board", "archived": false, "private": false, "fork": false},
          {"name": "design", "archived": false, "private": false, "fork": false},
          {"name": "figure", "archived": false, "private": false, "fork": false},
          {"name": "hal", "archived": true, "private": false, "fork": false},
          {"name": "hopin", "archived": false, "private": false, "fork": false},
          {"name": "logline", "archived": false, "private": false, "fork": false},
          {"name": "marketplace", "archived": false, "private": false, "fork": false},
          {"name": "personas", "archived": false, "private": false, "fork": false},
          {"name": "platform", "archived": false, "private": false, "fork": false},
          {"name": "platform-secrets", "archived": false, "private": true, "fork": false},
          {"name": "presentator", "archived": false, "private": false, "fork": false},
          {"name": "quality", "archived": false, "private": false, "fork": false},
          {"name": "skat", "archived": false, "private": false, "fork": false},
          {"name": "songmaker", "archived": false, "private": false, "fork": false},
          {"name": "speech", "archived": false, "private": false, "fork": false},
          {"name": "tandem", "archived": false, "private": false, "fork": false},
          {"name": "video", "archived": false, "private": false, "fork": false},
          {"name": "webauth", "archived": false, "private": false, "fork": false},
          {"name": "ACE-Step-1.5", "archived": false, "private": false, "fork": true}
        ]
      JSON
    }
  }

  expect_failures = [output.managed_repositories]
}

run "a_managed_repository_listed_as_a_fork_fails" {
  command = plan

  plan_options {
    target = [data.github_rest_api.organisation_repositories, data.github_rest_api.code_scanning_default_setup]
  }

  override_data {
    target = data.github_rest_api.organisation_repositories
    values = {
      code    = 200
      headers = "{}"
      body    = <<-JSON
        [
          {"name": "aco", "archived": false, "private": false, "fork": true},
          {"name": "agents", "archived": false, "private": false, "fork": false},
          {"name": "board", "archived": false, "private": false, "fork": false},
          {"name": "design", "archived": false, "private": false, "fork": false},
          {"name": "figure", "archived": false, "private": false, "fork": false},
          {"name": "hal", "archived": true, "private": false, "fork": false},
          {"name": "hopin", "archived": false, "private": false, "fork": false},
          {"name": "logline", "archived": false, "private": false, "fork": false},
          {"name": "marketplace", "archived": false, "private": false, "fork": false},
          {"name": "personas", "archived": false, "private": false, "fork": false},
          {"name": "platform", "archived": false, "private": false, "fork": false},
          {"name": "platform-secrets", "archived": false, "private": true, "fork": false},
          {"name": "presentator", "archived": false, "private": false, "fork": false},
          {"name": "quality", "archived": false, "private": false, "fork": false},
          {"name": "skat", "archived": false, "private": false, "fork": false},
          {"name": "songmaker", "archived": false, "private": false, "fork": false},
          {"name": "speech", "archived": false, "private": false, "fork": false},
          {"name": "tandem", "archived": false, "private": false, "fork": false},
          {"name": "video", "archived": false, "private": false, "fork": false},
          {"name": "webauth", "archived": false, "private": false, "fork": false},
          {"name": "ACE-Step-1.5", "archived": false, "private": false, "fork": true}
        ]
      JSON
    }
  }

  expect_failures = [output.managed_repositories]
}

run "a_listing_with_a_next_page_cannot_be_judged" {
  command = plan

  plan_options {
    target = [data.github_rest_api.organisation_repositories, data.github_rest_api.code_scanning_default_setup]
  }

  override_data {
    target = data.github_rest_api.organisation_repositories
    values = {
      code    = 200
      headers = "{\"Link\": [\"<https://api.github.com/organizations/1/repos?per_page=100&page=2>; rel=\\\"next\\\"\"]}"
      body    = <<-JSON
        [
          {"name": "aco", "archived": false, "private": false, "fork": false},
          {"name": "agents", "archived": false, "private": false, "fork": false},
          {"name": "board", "archived": false, "private": false, "fork": false},
          {"name": "design", "archived": false, "private": false, "fork": false},
          {"name": "figure", "archived": false, "private": false, "fork": false},
          {"name": "hal", "archived": true, "private": false, "fork": false},
          {"name": "hopin", "archived": false, "private": false, "fork": false},
          {"name": "logline", "archived": false, "private": false, "fork": false},
          {"name": "marketplace", "archived": false, "private": false, "fork": false},
          {"name": "personas", "archived": false, "private": false, "fork": false},
          {"name": "platform", "archived": false, "private": false, "fork": false},
          {"name": "platform-secrets", "archived": false, "private": true, "fork": false},
          {"name": "presentator", "archived": false, "private": false, "fork": false},
          {"name": "quality", "archived": false, "private": false, "fork": false},
          {"name": "skat", "archived": false, "private": false, "fork": false},
          {"name": "songmaker", "archived": false, "private": false, "fork": false},
          {"name": "speech", "archived": false, "private": false, "fork": false},
          {"name": "tandem", "archived": false, "private": false, "fork": false},
          {"name": "video", "archived": false, "private": false, "fork": false},
          {"name": "webauth", "archived": false, "private": false, "fork": false},
          {"name": "ACE-Step-1.5", "archived": false, "private": false, "fork": true}
        ]
      JSON
    }
  }

  expect_failures = [output.managed_repositories]
}

run "a_listing_read_without_status_200_cannot_be_judged" {
  command = plan

  plan_options {
    target = [data.github_rest_api.organisation_repositories, data.github_rest_api.code_scanning_default_setup]
  }

  override_data {
    target = data.github_rest_api.organisation_repositories
    values = {
      code    = 404
      headers = "{}"
      body    = "{\"message\": \"Not Found\"}"
    }
  }

  expect_failures = [output.managed_repositories]
}

run "a_repository_with_default_setup_on_fails" {
  command = plan

  plan_options {
    target = [data.github_rest_api.organisation_repositories, data.github_rest_api.code_scanning_default_setup]
  }

  override_data {
    target = data.github_rest_api.organisation_repositories
    values = {
      code    = 200
      headers = "{}"
      body    = <<-JSON
        [
          {"name": "aco", "archived": false, "private": false, "fork": false},
          {"name": "agents", "archived": false, "private": false, "fork": false},
          {"name": "board", "archived": false, "private": false, "fork": false},
          {"name": "design", "archived": false, "private": false, "fork": false},
          {"name": "figure", "archived": false, "private": false, "fork": false},
          {"name": "hal", "archived": true, "private": false, "fork": false},
          {"name": "hopin", "archived": false, "private": false, "fork": false},
          {"name": "logline", "archived": false, "private": false, "fork": false},
          {"name": "marketplace", "archived": false, "private": false, "fork": false},
          {"name": "personas", "archived": false, "private": false, "fork": false},
          {"name": "platform", "archived": false, "private": false, "fork": false},
          {"name": "platform-secrets", "archived": false, "private": true, "fork": false},
          {"name": "presentator", "archived": false, "private": false, "fork": false},
          {"name": "quality", "archived": false, "private": false, "fork": false},
          {"name": "skat", "archived": false, "private": false, "fork": false},
          {"name": "songmaker", "archived": false, "private": false, "fork": false},
          {"name": "speech", "archived": false, "private": false, "fork": false},
          {"name": "tandem", "archived": false, "private": false, "fork": false},
          {"name": "video", "archived": false, "private": false, "fork": false},
          {"name": "webauth", "archived": false, "private": false, "fork": false},
          {"name": "ACE-Step-1.5", "archived": false, "private": false, "fork": true},
          {"name": "retired-project", "archived": true, "private": false, "fork": false}
        ]
      JSON
    }
  }

  override_data {
    target = data.github_rest_api.code_scanning_default_setup
    values = {
      code    = 200
      headers = "{}"
      body    = "{\"state\": \"configured\"}"
    }
  }

  expect_failures = [output.managed_repositories]
}

run "a_default_setup_read_without_status_200_cannot_be_judged" {
  command = plan

  plan_options {
    target = [data.github_rest_api.organisation_repositories, data.github_rest_api.code_scanning_default_setup]
  }

  override_data {
    target = data.github_rest_api.organisation_repositories
    values = {
      code    = 200
      headers = "{}"
      body    = <<-JSON
        [
          {"name": "aco", "archived": false, "private": false, "fork": false},
          {"name": "agents", "archived": false, "private": false, "fork": false},
          {"name": "board", "archived": false, "private": false, "fork": false},
          {"name": "design", "archived": false, "private": false, "fork": false},
          {"name": "figure", "archived": false, "private": false, "fork": false},
          {"name": "hal", "archived": true, "private": false, "fork": false},
          {"name": "hopin", "archived": false, "private": false, "fork": false},
          {"name": "logline", "archived": false, "private": false, "fork": false},
          {"name": "marketplace", "archived": false, "private": false, "fork": false},
          {"name": "personas", "archived": false, "private": false, "fork": false},
          {"name": "platform", "archived": false, "private": false, "fork": false},
          {"name": "platform-secrets", "archived": false, "private": true, "fork": false},
          {"name": "presentator", "archived": false, "private": false, "fork": false},
          {"name": "quality", "archived": false, "private": false, "fork": false},
          {"name": "skat", "archived": false, "private": false, "fork": false},
          {"name": "songmaker", "archived": false, "private": false, "fork": false},
          {"name": "speech", "archived": false, "private": false, "fork": false},
          {"name": "tandem", "archived": false, "private": false, "fork": false},
          {"name": "video", "archived": false, "private": false, "fork": false},
          {"name": "webauth", "archived": false, "private": false, "fork": false},
          {"name": "ACE-Step-1.5", "archived": false, "private": false, "fork": true},
          {"name": "retired-project", "archived": true, "private": false, "fork": false}
        ]
      JSON
    }
  }

  override_data {
    target = data.github_rest_api.code_scanning_default_setup
    values = {
      code    = 403
      headers = "{}"
      body    = "{\"state\": \"not-configured\"}"
    }
  }

  expect_failures = [output.managed_repositories]
}

run "a_default_setup_answer_without_a_state_fails" {
  command = plan

  plan_options {
    target = [data.github_rest_api.organisation_repositories, data.github_rest_api.code_scanning_default_setup]
  }

  override_data {
    target = data.github_rest_api.organisation_repositories
    values = {
      code    = 200
      headers = "{}"
      body    = <<-JSON
        [
          {"name": "aco", "archived": false, "private": false, "fork": false},
          {"name": "agents", "archived": false, "private": false, "fork": false},
          {"name": "board", "archived": false, "private": false, "fork": false},
          {"name": "design", "archived": false, "private": false, "fork": false},
          {"name": "figure", "archived": false, "private": false, "fork": false},
          {"name": "hal", "archived": true, "private": false, "fork": false},
          {"name": "hopin", "archived": false, "private": false, "fork": false},
          {"name": "logline", "archived": false, "private": false, "fork": false},
          {"name": "marketplace", "archived": false, "private": false, "fork": false},
          {"name": "personas", "archived": false, "private": false, "fork": false},
          {"name": "platform", "archived": false, "private": false, "fork": false},
          {"name": "platform-secrets", "archived": false, "private": true, "fork": false},
          {"name": "presentator", "archived": false, "private": false, "fork": false},
          {"name": "quality", "archived": false, "private": false, "fork": false},
          {"name": "skat", "archived": false, "private": false, "fork": false},
          {"name": "songmaker", "archived": false, "private": false, "fork": false},
          {"name": "speech", "archived": false, "private": false, "fork": false},
          {"name": "tandem", "archived": false, "private": false, "fork": false},
          {"name": "video", "archived": false, "private": false, "fork": false},
          {"name": "webauth", "archived": false, "private": false, "fork": false},
          {"name": "ACE-Step-1.5", "archived": false, "private": false, "fork": true},
          {"name": "retired-project", "archived": true, "private": false, "fork": false}
        ]
      JSON
    }
  }

  override_data {
    target = data.github_rest_api.code_scanning_default_setup
    values = {
      code    = 200
      headers = "{}"
      body    = "{}"
    }
  }

  expect_failures = [output.managed_repositories]
}
