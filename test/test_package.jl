using Test, PipeWireAORTC, TOML
const P = PipeWireAORTC

@testset "optional three-package graph integration" begin
    project = TOML.parsefile(joinpath(P.package_root(), "Project.toml"))
    graph_packages = ("FilterGraphAlgorithms", "FilterGraphs", "FilterGraphPipeWire")
    @test project["weakdeps"]["FilterGraphs"] == "8053475d-7091-4a8a-adbc-8ed688b6da8d"
    @test Set(project["extensions"]["PipeWireAORTCGraphExt"]) == Set(graph_packages)
    for retired in ("JuliaFilterGraph", "FilterGraphIsland")
        @test !haskey(project["weakdeps"], retired)
        for extension in (
            "PipeWireAORTCGraphExt",
            "PipeWireAORTCCalibrationExt",
            "PipeWireAORTCOffsetsExt",
        )
            @test retired ∉ project["extensions"][extension]
        end
    end
    @test all(name -> !haskey(project["deps"], name), graph_packages)
    @test all(name -> haskey(project["deps"], name), ("Agent", "Clocks", "Hsm"))
    @test project["extensions"]["PipeWireAORTCOpticsExt"] == "AdaptiveOpticsSim"
end

@testset "callable package modules and operational scripts" begin
    @test Base.PkgId(P) ==
        Base.PkgId(Base.UUID("a3e2c7da-f73f-4284-8482-36ac422b34e6"), "PipeWireAORTC")
    @test P.MediaSession.SessionAdmission === P.SessionAdmission
    @test !isdefined(P.MediaSession, :SessionCLI)
    @test P.SessionAdmission.SessionConfiguration === P.SessionConfiguration
    @test P.SessionCLI.SessionLaunch === P.SessionLaunch
    @test P.SessionCLI.SessionInstall === P.SessionInstall
    for name in (
        :Common,
        :Placement,
        :Schemas,
        :DeploymentConfiguration,
        :SessionConfiguration,
        :SessionInstall,
        :SessionRuntime,
        :SessionClient,
        :CalibrationEndpoint,
        :CalibrationAcquisition,
        :SessionCLI,
        :OwnerBootstrapRuntime,
        :ParameterSource,
        :SourceControl,
    )
        @test Base.ispublic(P, name)
        @test parentmodule(getproperty(P, name)) === P
    end
    for (owner, operations) in (
        P.SessionRuntime => (:session_status, :ensure_running!),
        P.SourceControl => (:resolve_pending!, :publish!, :publish_rejection!, :apply!),
        P.AOSOwner => (
            :command_shapes,
            :command_items,
            :verify_external_pupil_declaration,
            :verify_pupil_source_declaration,
        ),
        P.InstrumentDefinition => (:mirror_properties, :verify_declaration),
        P.Placement => (:pin_loop!,),
    )
        for operation in operations
            @test Base.ispublic(owner, operation)
            @test Docs.hasdoc(owner, operation)
        end
    end
    for (script, name) in (
        ("configuration", :SessionConfiguration),
        ("launch", :SessionLaunch),
        ("install", :SessionInstall),
        ("cli", :SessionCLI),
    )
        sandbox = Module(gensym(:OperationalScript))
        Base.include(sandbox, joinpath(P.package_root(), "session_" * script * ".jl"))
        @test Base.invokelatest(getproperty, sandbox, name) === getproperty(P, name)
    end
end
