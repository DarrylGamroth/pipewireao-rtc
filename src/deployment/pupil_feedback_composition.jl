# The standalone source has no WFS frontend or graph parameter adoption. Its
# accepted physical projection is selected explicitly in generated RTC data.
function validate_pupil_equivalence end
function validate_pupil_source end

function finish_feedback(::PupilFeedback, plan, source, mapping)
    (; mainroot, componentroot, destination, document, prefix, namespace, receiver, role) = plan
    (; main, owner, rtc, paced) = source
    (; index, selection, reports, command_order, contract, matrices) = mapping
    output = checked_path(destination)
    calibration = document["calibration"]
    simulation = source.upstream
    role == main["source-owner"] || throw(
        ArgumentError("pupil source receiver must belong to the declared source owner")
    )
    configarg = findfirst(==("--config"), owner["argv"])
    configarg !== nothing &&
    configarg < length(owner["argv"]) &&
    owner["argv"][configarg+1] == "@PACKAGE@/" * receiver["simulation_configuration"] ||
        throw(
            ArgumentError(
                "pupil source owner does not execute its declared simulation configuration"
            ),
        )
    simulation["version"] === 5 &&
    simulation["mode"] == "pupil-source" &&
    simulation["mirror"] == receiver["mirror"] || throw(
        ArgumentError(
            "pupil-source composition requires its declared version-5 physical mirror"
        ),
    )
    reference = first(values(reports))
    all(
        report ->
            report["upstream_prescription_identity"] ==
            reference["upstream_prescription_identity"] &&
            report["recipe"] == reference["recipe"] &&
            report["provenance"] == reference["provenance"],
        values(reports),
    ) || throw(
        ArgumentError("physical branches do not share their calibrated mirror and recipe"),
    )
    simulation["rtc_configuration"] == receiver["rtc_configuration"] ||
        throw(ArgumentError("pupil source RTC selection is disconnected"))
    for (name, row) in contract["branches"]
        row["modes"] == reports[name]["recipe"]["branch_modes"][name] ||
            throw(ArgumentError("physical branch mode authority differs from calibration"))
    end
    contract["calibration_identity"] == index["calibration_identity"] &&
    contract["command_order"] == command_order || throw(
        ArgumentError(
            "physical receiver identity differs from selected calibration or instrument"
        ),
    )
    Base.require(Main, :AdaptiveOpticsSim)
    Base.require(Main, :AdaptiveOpticsSimPipeWireHIL)
    Base.require(Main, :AdaptiveOpticsCalibration)
    Base.require(Main, :FilterGraphPipeWire)
    equivalence = Base.invokelatest(
        validate_pupil_equivalence,
        mainroot,
        componentroot,
        simulation,
        reference,
        matrices["projection"];
        mirror = receiver["mirror"],
        prefix,
    )
    selected_rtc = "generated/physical-offset-calibration/rtc.yaml"
    !ispath(joinpath(mainroot, dirname(selected_rtc))) ||
        throw(ArgumentError("physical calibration selection destination must be fresh"))
    selected_document = deepcopy(rtc.authoring)
    selected_document["instrument"] = relpath(
        rtc.instrument.path, joinpath(mainroot, dirname(selected_rtc))
    )
    selected_document["calibration_identity"] = index["calibration_identity"]
    selected_publication = "generated/physical-offset-calibration/instrument.json"
    selected_document["publication"] = selected_publication
    publication = InstrumentConfiguration.json_value(
        InstrumentConfiguration.publication(
            D.relative_asset(mainroot, receiver["rtc_configuration"])
        ),
    )
    publication["calibration_identity"] = index["calibration_identity"]
    paced["rtc_configuration"] = selected_rtc
    paced["calibration_identity"] = index["calibration_identity"]
    paced["instrument"] = selected_publication
    !ispath(output) || throw(ArgumentError("feedback output must be fresh"))
    mkpath(dirname(output))
    mktempdir(dirname(output); prefix = ".pupil-feedback-") do temporary
        files = Dict{String,String}()
        function write_override(relative, document; yaml = false)
            file = joinpath(
                temporary, string(length(files)) * "." * (yaml ? "yaml" : "json")
            )
            yaml ?
            Common.write_yaml(
                file,
                document;
                header = "Generated from explicit physical calibration selection; regenerate with prepare_feedback.",
            ) : Common.write_json(file, document)
            files[relative] = file
            return file
        end
        write_override(receiver["configuration"], contract; yaml = true)
        # Validate exactly the strict v2 contract after rebasing its FITS paths
        # to the composed application; the final check below uses these bytes.
        write_override(receiver["simulation_configuration"], paced)
        rtcfile = write_override(selected_rtc, selected_document; yaml = true)
        write_override(selected_publication, publication)
        receipt = Dict(
            "version" => 1,
            "calibration_identity" => index["calibration_identity"],
            "calibration_index_sha256" => selection["calibration_index_sha256"],
            "component_calibration" => "components/" * namespace * "/" * calibration,
            "source_prescription_identity" => simulation["prescription_identity"],
            "original_calibration_identity" => rtc.document["calibration_identity"],
            "original_deployment_sha256" =>
                Common.sha256_file(joinpath(mainroot, "deployment.conf")),
            "original_simulation_sha256" => Common.sha256_file(
                D.relative_asset(mainroot, receiver["simulation_configuration"])
            ),
            "original_rtc_configuration" => receiver["rtc_configuration"],
            "original_rtc_sha256" => Common.sha256_file(
                D.relative_asset(mainroot, receiver["rtc_configuration"])
            ),
            "rtc_configuration" =>
                Dict("path" => selected_rtc, "sha256" => Common.sha256_file(rtcfile)),
            "physical_equivalence" => equivalence,
        )
        write_override(
            "generated/physical-offset-calibration/selection.yaml", receipt; yaml = true
        )
        # Explicit calibration selection creates a new sealed base. The normal
        # compositor continues protecting both input instrument publications.
        selected_base = joinpath(temporary, "selected-base")
        cp(mainroot, selected_base)
        for relative in (
            selected_rtc,
            selected_publication,
            receiver["simulation_configuration"],
            "generated/physical-offset-calibration/selection.yaml",
        )
            target = joinpath(selected_base, relative)
            mkpath(dirname(target))
            cp(pop!(files, relative), target; force = true)
        end
        cp(
            joinpath(mainroot, "deployment.conf"),
            joinpath(
                selected_base,
                "generated/physical-offset-calibration/original-deployment.conf",
            ),
        )
        cp(
            D.relative_asset(mainroot, receiver["simulation_configuration"]),
            joinpath(
                selected_base,
                "generated/physical-offset-calibration/original-simulation.conf",
            ),
        )
        selected_spec = deepcopy(main)
        selected_spec["instrument"] = selected_publication
        Common.write_json(joinpath(selected_base, "deployment.conf"), selected_spec)
        seal!(selected_base)
        staged = compose_feedback(plan, selected_base, temporary, files)
        Base.invokelatest(
            validate_pupil_source,
            staged,
            receiver["simulation_configuration"],
            receiver["configuration"];
            prefix,
        )
        mv(staged, output)
        return output
    end
end
