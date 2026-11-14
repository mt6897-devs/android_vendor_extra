release() {
    local device=""
    local skip_ota=false

    for arg in "$@"; do
        case "$arg" in
            --no-ota|-n) skip_ota=true ;;
            -*) echo "[ERROR] Unknown option: $arg"; return 1 ;;
            *)
                [[ -z "$device" ]] || { echo "[ERROR] Unexpected argument: $arg"; return 1; }
                device="$arg"
                ;;
        esac
    done

    [[ -n "$device" ]] || { echo "[ERROR] Usage: release <device> [--no-ota|-n]"; return 1; }

    echo "[INFO] Starting ROM build for device: ${device}"
    #breakfast "${device}" || { echo "[ERROR] breakfast failed"; return 1; }
    #mka installclean || { echo "[ERROR] installclean failed"; return 1; }
    #mka bacon || { echo "[ERROR] Build failed"; return 1; }

    # Release ROM
    OTA_REPO="mt6897-devs/OTA"
    OTA_DIR="${ANDROID_BUILD_TOP}/ota"

    echo "[INFO] Starting release process"

    # Build info
    build_props="${OUT}/product/etc/build.prop"
    filename=$(grep -oP '(?<=ro.lineage.version=).*' "${build_props}")
    filename="lineage-${filename}.zip"
    if [ ! -f "${OUT}/${filename}" ]; then
        echo "[ERROR] ROM file not found: ${filename}"
        return 1
    fi
    echo "[INFO] ROM: ${filename}"

    # Figure OTA tag
    git ls-remote --tags "https://github.com/${OTA_REPO}.git" \
        | grep -oP 'refs/tags/\K[0-9]+(?=\.0$)' \
        | sort -n \
        | tail -1 > /tmp/ota_tag || true

    if [ -s /tmp/ota_tag ]; then
        current_tag="$(cat /tmp/ota_tag).0"
        next_tag="$(( ${current_tag%.0} + 1 )).0"
    else
        current_tag="1.0"
        next_tag="2.0"
    fi

    echo "[INFO] Current tag: ${current_tag}"
    echo "[INFO] Next tag: ${next_tag}"

    # OTA repo clone
    rm -rf "${OTA_DIR}" || true
    git clone "https://github.com/${OTA_REPO}.git" "${OTA_DIR}" || { echo "[ERROR] OTA repo clone failed"; return 1; }
    cd "${OTA_DIR}" || return 1

    # Guarded OTA JSON step
    if [ "${skip_ota}" = "false" ]; then
        echo "[INFO] Updating OTA JSON file..."
        echo "[INFO] OTA JSON: ${json_file}"

        lineage_version=$(grep -oP '(?<=ro.lineage.build.version=).*' "${build_props}")
        android_version=$(grep -oP '(?<=ro.build.version.release=).*' "${build_props}")
        datetime=$(grep -oP '(?<=ro.build.date.utc=).*' "${build_props}")

        size=$(stat -c%s "${OUT}/${filename}")
        id=$(awk '{print $device}' "${OUT}/${filename}.sha256sum" 2>/dev/null || sha256sum "${OUT}/${filename}" | awk '{print $device}')

        json_file="lineage-${lineage_version}.json"

        release_url="https://github.com/${OTA_REPO}/releases/download/${next_tag}/${filename}"

        # Prepare OTA JSON entry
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

        echo "${ota_entry}" > "${json_file}"

        git add "${json_file}" || true
        git commit -m "Update ${json_file%.json} ($(date +%Y%m%d))" || echo "[INFO] Nothing to commit"
        git push origin main || echo "[WARNING] Failed to push OTA JSON"
    else
        echo "[INFO] Skipping OTA JSON update (--no-ota flag active)"
    fi

    # Release push
    release_title="${filename%.zip}"
    assets=(
        "${OUT}/${filename}"
        "${OUT}/boot.img"
        "${OUT}/init_boot.img"
        "${OUT}/vendor_boot.img"
    )

    echo "[INFO] Creating GitHub release ${next_tag}"
    gh release create "${next_tag}" "${assets[@]}" \
        --repo "${OTA_REPO}" \
        --title "${release_title}" \
        --notes ""

    # Cleanup
    cd "${ANDROID_BUILD_TOP}" || return 1
    rm -rf "${OTA_DIR}" || true

    echo "[INFO] Release ${next_tag} completed successfully"
}

sync_apply_patches() {
    cd "${ANDROID_BUILD_TOP}" || return 1
    repo sync --force-sync -j$(nproc) || return 1

    local patches="${ANDROID_BUILD_TOP}/vendor/extra/patches"

    for patch in $(find "${patches}" -type f -name '*.patch'); do
        local project="${patch#"${patches}/"}"
        project="${project%/*}"

        cd "${ANDROID_BUILD_TOP}/${project}" || return 1

        if ! git am --no-gpg-sign "${patch}"; then
            echo "Failed to apply patch. Aborting."
            git am --abort &>/dev/null
            cd "${ANDROID_BUILD_TOP}"
            return 1
        fi
    done

    cd "${ANDROID_BUILD_TOP}"
}
