
# Calibration of probes
using GLMakie
using DAQCore
using DAQHDF5
using DAQSimpleScripts
using MQTTClient
using DAQMQTT
using DAQespmcp
using Psychro
using Statistics
import Polynomials: Polynomial

mutable struct PwmControler <: AbstractOutputDev
    devname::String
    client::Any
    toml::Dict{String,Any}
    topics::Vector{String}
    pwm::Vector{Vector{Int}}
    actual_pwm::Vector{Int}
    #velfun::(Any
end

function PwmControler(devname, toml::Dict{String,Any})
    pwm = [round.(Int, p) for p in toml["calibr"]["pwm"]]

    topics = [f["topic"] for f in toml["flowmeter"]]

    broker = toml["broker"]
    
    client = reconnect(toml["broker"])

    return PwmControler(devname, client, toml, topics, pwm, [255,255,255,255])
end

function makevelfun(toml)
    
end
function reconnect!(dev::PwmControler)
    dev.client = reconnect(dev.toml["broker"])
end

function reconnect(broker::Dict{String,Any})
    ip = broker["ip"]
    if !haskey(broker, "port")
        port = 1883
    else
        port = broker["port"]
    end

    if !haskey(broker, "user")
        client, conn = MakeConnection(ip, port)
    else
        user = broker["user"]
        password = broker["password"]
        client, conn = MakeConnection(ip, port, user=User(user, password))
    end

    MQTTClient.connect(client, conn)
    return client
end

    
DAQCore.devname(dev::PwmControler) = dev.devname
DAQCore.devtype(dev::PwmControler) = "PwmControler"
DAQCore.numaxes(dev::PwmControler) = 1 #length(dev.topics)
DAQCore.axesnames(dev::PwmControler) = ["idx"] #dev.topics

function setpwm!(dev::PwmControler, pwm)
    if length(pwm) != length(dev.topics)
        error("Wrong number of PWMs")
    end
    N = length(dev.topics)
    
    for (i, p, topic) in zip(1:N, pwm, dev.topics)
        pp = round(Int,p)
        publish(dev.client, topic, string(pp), retain=true)
        dev.actual_pwm[i] = pp
    end

end
function DAQCore.moveto!(dev::PwmControler, idx)
    i = round(Int,idx[1])
    if i < 1 || i > length(dev.pwm)
        error("No PWM point $i")
    end

    setpwm!(dev, dev.pwm[i])
end

DAQCore.devposition(dev::PwmControler) = dev.actual_pwm
DAQCore.stopoutputdev(dev::PwmControler) = nothing
DAQCore.waituntildone(dev::PwmControler) = nothing


function create_dev(toml)
    broker = toml["broker"]
    ip = broker["ip"]
    port = broker["port"]
    user = broker["user"]
    password = broker["password"]
    
    # Environmental conditions
    env = toml["env"]
    dev_patm = MQTTTopic("patm", env["pressure"], Float64; broker=ip, port=port,
                         user=user, password=password, unit="Pa")
    dev_temp = MQTTTopic("temp", env["temperature"], Float64; broker=ip, port=port,
                         user=user, password=password, unit="°C")

    # Flow meter
    flow = toml["flowmeter"]
    aitopic = [f["analoginput"]["topic"] for f in flow]
    aidevname = [f["devname"] for f in flow]
    dev_flow = [MQTTTopic(dn, ai, Float64; broker=ip, port=port,
                          user=user, password=password, unit="V")
                for (dn,ai) in zip(aidevname, aitopic)]

    # Analog input
    aitoml = toml["analoginput"]
    dev_ai = EspMcpClient(devname = aitoml["devname"],
                          ip = aitoml["ip"],
                          port = aitoml["port"],
                          vref = aitoml["vref"])
    daqconfigdev(dev_ai, avg=1, period=10, fps=100)
    
    devices = [dev_temp; dev_patm; dev_flow; dev_ai]

    dev = DeviceSet("devices", devices, 1)
    publish(dev_flow[1].client, "pwm/AVG", "20"; retain=true)
    publish(dev_flow[1].client, "pwm/MEAS", "1"; retain=true)
    
    
    return dev
end

function config_dev(dev; time=10, avg=1, period=10)
    ns = round(Int, time/(avg*period*1e-3))
    ndev = length(dev.devices)

    for i in 1:(ndev-1)
        daqconfigdev(dev[i], time=time)
    end
    daqconfigdev(dev[ndev], avg=avg, period=period, fps=ns)
    
    
end


function calibrplan(toml)
    controler = PwmControler("pwm", toml)
    nramps = toml["calibr"]["nramps"]
    npwm = length(controler.pwm)
    idx_pts = repeat(collect(1:npwm), nramps)
    pts = DaqPoints(idx=idx_pts)

    return DaqPlan(controler, pts)
    
end


function makeviewfun(toml, isensor)

    nflow = length(toml["flowmeter"])
    velfun = calibr_velocity(toml)
    
    fig=Figure()
    titulo = Observable("Sensor $isensor")
    
    ax = Axis(fig[1,1], xlabel="Velocidade (m/s)", ylabel="Tensão (V)",
              title=titulo)
    ax2 = Axis(fig[1,2], xlabel="Tempo (s)", ylabel="Tensão (V)")
    
    U = Observable(Float64[])  
    E = Observable(Float64[])
    #rhon = Psychro.density(DryAir, 273.15, 101325.0)
    Ua = Observable(Float64[])
    Ea = Observable(Float64[])

    Et = Observable(Point2{Float64}[])
    
    
    scatter!(ax, U, E)
    scatter!(ax, Ua, Ea, color=:red, markersize=10)

    lines!(ax2, Et)

    #viewfun(i, X, point, params)
    function calviewfun(i, X, point, params)
        titulo[] = "Ponto $i, sensor $isensor"
        temp = mean(X["temp"][:]) + 273.15
        patm = mean(X["patm"][:])
        Ux = velfun(X)
        
        Qk = [mean(X["Q$k"][:]) for k in 1:nflow]
        Q = sum(Qk)
        
        ee  = X["ai"][isensor]
        e = mean(ee)
        t = samplingtimes(X["ai"])
        
        Ua[] = [Ux]
        Ea[] = [e]
        Et[] = Point.(t, ee)

        println("Temperatura: $temp")
        println("Pressão: $patm")
        println("Sensor $isensor: $e ± $(std(ee))")
        println("Medidores de vazão:")
        for k in 1:nflow
            println("  Q[$k]: $(Qk[k])")
        end
        
        if i > 0
            u1 = U[]
            e1 = E[]
            push!(u1, Ux)
            push!(e1, e)
            U[] = u1
            E[] = e1
        end
        autolimits!(ax)
        autolimits!(ax2)
        
    end
    return fig, calviewfun
end
function calibration(toml, dev, plan, sensor, fname)
    
    config = DaqConfig(sensor=sensor)
    setup = ExperimentSetup(dev, plan, nothing, nothing)
    fig, vfun = makeviewfun(toml, sensor)
    config_dev(dev)
    experiment = DaqExpSingleFile(fname, config, setup, true)

    display(fig)

    execute_experiment(experiment, vfun, twait=10)
    
end

function calibr_velocity(toml)

    flow = toml["flowmeter"]
    cal = toml["calibr"]
    env = toml["env"]
    
    # Surface area of the wind tunnel
    area = cal["area"]

    # Velocity factor
    fv = cal["fv"]

    # Setup polynomials for computing mass flow rate from current
    pflow = [Polynomial(f["calibration"]["coeffs"]) for f in flow]

    # Setup polynomials for computing current from analog input voltage
    pcurr = [Polynomial(f["analoginput"]["coeffs"])
             for f in flow]
    
    # Function to            
    function velocity(X)
        T = mean(X["temp"][1]) + 273.15
        P = mean(X["patm"][1])
        rho = Psychro.density(DryAir, T, P)
        mtot = 0.0
        for (k,f) in enumerate(flow)
            dn = f["devname"]
            E = mean(X[dn][1])
            I = pcurr[k](E)
            m = pflow[k](I)
            mtot += m
        end

        return fv * mtot / (rho * area)
        
    end
    
end
