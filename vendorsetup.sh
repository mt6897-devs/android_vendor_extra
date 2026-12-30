release() {
    local device="$1"

    [[ $# -eq 1 && "$device" != -* ]] || { echo "[ERROR] Usage: release <device>"; return 1; }

    echo "[INFO] Starting ROM build for device: ${device}"
    breakfast "${device}" || { echo "[ERROR] breakfast failed"; return 1; }
    mka installclean || { echo "[ERROR] installclean failed"; return 1; }
    mka bacon || { echo "[ERROR] Build failed"; return 1; }

    # Release ROM
    local OTA_REPO="mt6897-devs/OTA"
    local OTA_DIR="${ANDROID_BUILD_TOP}/ota"

    echo "[INFO] Starting release process"

    # Build info
    local build_props="${OUT}/product/etc/build.prop"
    local filename
    filename="lineage-$(grep -oP '(?<=ro.lineage.version=).*' "${build_props}").zip"
    if [ ! -f "${OUT}/${filename}" ]; then
        echo "[ERROR] ROM file not found: ${filename}"
        return 1
    fi
    echo "[INFO] ROM: ${filename}"

    # Figure OTA tag
    local remote_tags last_tag current_tag next_tag
    remote_tags=$(git ls-remote --tags "https://github.com/${OTA_REPO}.git") \
        || { echo "[ERROR] Failed to read remote tags"; return 1; }
    last_tag=$(echo "${remote_tags}" | grep -oP 'refs/tags/\K[0-9]+(?=\.0$)' | sort -n | tail -1)

    current_tag="${last_tag:-1}.0"
    next_tag="$(( ${last_tag:-1} + 1 )).0"

    echo "[INFO] Current tag: ${current_tag}"
    echo "[INFO] Next tag: ${next_tag}"

    # GitHub release
    local assets=(
        "${OUT}/${filename}"
        "${OUT}/boot.img"
        "${OUT}/init_boot.img"
        "${OUT}/vendor_boot.img"
    )

    echo "[INFO] Creating GitHub release ${next_tag}"
    gh release create "${next_tag}" "${assets[@]}" \
        --repo "${OTA_REPO}" \
        --title "${filename%.zip}" \
        --notes "" \
        || { echo "[ERROR] GitHub release failed"; return 1; }

    # OTA JSON
    local lineage_version datetime size id json_file release_url ota_entry

    lineage_version=$(grep -oP '(?<=ro.lineage.build.version=).*' "${build_props}")
    datetime=$(grep -oP '(?<=ro.build.date.utc=).*' "${build_props}")
    size=$(stat -c%s "${OUT}/${filename}")
    id=$(awk '{print $1}' "${OUT}/${filename}.sha256sum" 2>/dev/null \
        || sha256sum "${OUT}/${filename}" | awk '{print $1}')

    json_file="lineage-${lineage_version}.json"
    release_url="https://github.com/${OTA_REPO}/releases/download/${next_tag}/${filename}"

    echo "[INFO] Updating OTA JSON: ${json_file}"

    rm -rf "${OTA_DIR}"
    git clone "https://github.com/${OTA_REPO}.git" "${OTA_DIR}" \
        || { echo "[ERROR] OTA repo clone failed"; return 1; }

    ota_entry=$(jq -n \
        --arg datetime "${datetime}" \
        --arg filename "${filename}" \
        --arg id "${id}" \
        --argjson size "${size}" \
        --arg version "${lineage_version}" \
        --arg url "${release_url}" \
        '{
          response: [
            {
              datetime: $datetime,
              filename: $filename,
              id: $id,
              romtype: "UNOFFICIAL",
              size: $size,
              url: $url,
              version: $version
            }
          ]
        }') || { echo "[ERROR] Failed to create OTA JSON"; return 1; }

    echo "${ota_entry}" > "${OTA_DIR}/${json_file}"

    git -C "${OTA_DIR}" add "${json_file}" \
        && git -C "${OTA_DIR}" commit -m "Update ${json_file%.json} ($(date +%Y%m%d))" \
        && git -C "${OTA_DIR}" push origin main \
        || { echo "[ERROR] Failed to push OTA JSON (kept in ${OTA_DIR})"; return 1; }

    rm -rf "${OTA_DIR}"

    echo "[INFO] Release ${next_tag} completed successfully"
}
