# shellcheck shell=bash
# Sourced by the cells that run LiteLLM's pinned image in Docker.

# litellm_image <manifest>: prints the image of LiteLLM that the manifest's Deployment names, else nothing.
litellm_image() {
  yq 'select(.kind == "Deployment" and .metadata.name == "litellm") | .spec.template.spec.containers[].image |
    select(test("^ghcr[.]io/berriai/litellm:"))' "$1"
}
